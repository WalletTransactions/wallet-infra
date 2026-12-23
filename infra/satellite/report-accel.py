#!/usr/bin/env python3
"""Контроллер ускорения отчётов: решает, можно ли считать отчёты на ПК, и держит гейт.

Служба wallet-report-accel (install-service.sh). Раз в INTERVAL секунд сравнивает реплику
с Pi (спека report-acceleration, D5) и открывает или закрывает гейт report-gate. Реплику,
которая не может догнать Pi, пересоздаёт через replica.sh.

  report-accel.py          работать службой
  report-accel.py --close  закрыть гейт и выйти (ExecStopPost)
"""
import json
import os
import selectors
import socket
import subprocess
import sys
import time
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
ENV = os.environ
WS = ENV.get("WALLET_SECRETS_ROOT", os.path.expanduser("~/.config/wallet-secrets"))
STATE = ENV.get("WALLET_STATE_ROOT", os.path.expanduser("~/.local/state/wallet-envs")) + "/prod"
# «Не ускорять»: off кладёт человек, без срока; hold — выкат wallet-api и wallet-report
# (infra/env/deploy-pi.sh). Забытый hold оборванного выката через HOLD_MAX не действует.
OFF = STATE + "/report-accel.off"
HOLD = STATE + "/report-accel.hold"
HOLD_MAX = 1800

INTERVAL = float(ENV.get("ACCEL_INTERVAL", 5))
STUCK = float(ENV.get("ACCEL_STUCK", 600))  # столько реплика может не догонять, пока Pi отвечает
DB = ENV.get("REPLICA_CONTAINER", "wallet-satellite-db-1")
GATE = ENV.get("ACCEL_GATE_CONTAINER", "wallet-satellite-report-gate-1")

SOURCE_SQL = """select json_build_object(
 'schema', (select max(version) from schema_migrations),
 'dirty', (select coalesce(bool_or(dirty), false) from schema_migrations),
 'slot', (select case when wal_status = 'lost' then 'lost' when active then 'active' else 'idle' end
            from pg_replication_slots where slot_name = 'wallet_replica' and database = current_database()),
 'seq', (select coalesce(json_object_agg(id, seq), '{}') from change_stream))"""
REPLICA_EXISTS_SQL = """select to_regclass('public.change_stream') is not null
 and to_regclass('replica.info') is not null
 and exists (select from pg_subscription s join pg_database d on d.oid = s.subdbid
              where d.datname = current_database() and s.subname = 'wallet_replica')"""
REPLICA_SQL = """select json_build_object(
 'schema', (select schema_version from replica.info),
 'copied', (select count(*) > 0 and bool_and(srsubstate = 'r') from pg_subscription_rel),
 'seq', (select coalesce(json_object_agg(id, seq), '{}') from change_stream))"""


def decide(source, replica, versions):
    """(готов, причина, что делать). Действие: None, 'wait' — ждать не дольше STUCK, 'recreate'.

    source и replica — ответы запросов выше; None — база не ответила. versions — (Pi, ПК).
    source читается раньше replica: реплика может быть новее, но не старее прочитанного.
    """
    if source is None:
        return False, "Pi не отвечает", None
    if replica is None:
        return False, "база на ПК не отвечает", None
    if source["dirty"]:
        return False, "на Pi идёт миграция", None
    if not replica.get("exists", True):
        return False, "реплики нет", "recreate"
    if source["slot"] in (None, "lost"):
        return False, "слот на Pi потерян", "recreate"
    if not replica["copied"]:
        return False, "копируются таблицы", "wait"
    if replica["schema"] != source["schema"]:
        return False, f"схема {replica['schema']}, на Pi {source['schema']}", "recreate"
    if source["slot"] != "active":
        return False, "реплика не подключена к Pi", "wait"
    if any(replica["seq"].get(k, -1) < v for k, v in source["seq"].items()):
        return False, "реплика отстаёт", "wait"
    if not versions[0] or versions[0] != versions[1]:
        return False, f"wallet-report: Pi {versions[0]}, ПК {versions[1]}", None
    return True, "готов", None


class Tracker:
    """Помнит историю решений: гистерезис гейта и моменты пересоздания."""

    def __init__(self, stuck=STUCK):
        self.stuck, self.open = stuck, False
        self.misses = 0
        self.waiting_since = None
        self.delay, self.next_recreate = 60, 0

    def step(self, now, ready, action):
        """(держать гейт открытым, пересоздать сейчас)."""
        if ready:
            self.misses, self.waiting_since, self.delay, self.next_recreate = 0, None, 60, 0
            self.open = True
            return True, False
        self.misses += 1
        # Одна осечка — это и запись, которая ещё едет. Потерянная реплика ждать не должна.
        if self.misses >= 2 or action == "recreate":
            self.open = False
        if action == "wait":
            self.waiting_since = self.waiting_since if self.waiting_since is not None else now
        else:
            self.waiting_since = None
        want = action == "recreate" or (self.waiting_since is not None and now - self.waiting_since >= self.stuck)
        if not want or now < self.next_recreate:
            return self.open, False
        self.waiting_since = None
        self.next_recreate, self.delay = now + self.delay, min(self.delay * 2, 1800)
        self.open = False
        return False, True


class Psql:
    """Постоянный psql в контейнере базы: вход на Pi по SCRAM дорог, каждые 5 с он не нужен."""

    def __init__(self, conninfo, password=None):
        self.conninfo, self.env, self.p = conninfo, dict(ENV, PGPASSWORD=password or ""), None

    def close(self):
        if self.p:
            self.p.kill()
            self.p.wait()
            self.p.stdin.close()
            self.p.stdout.close()
            self.p = None

    def ask(self, sql, timeout=3.0):
        """Одна строка ответа или None."""
        try:
            if self.p is None:
                self.p = subprocess.Popen(
                    ["docker", "exec", "-i", "-e", "PGPASSWORD", DB, "psql", "-XAtq", "-v", "ON_ERROR_STOP=1", self.conninfo],
                    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=self.env)
            self.p.stdin.write((" ".join(sql.split()) + ";\n\\echo\n").encode())
            self.p.stdin.flush()
            buf, end = b"", time.monotonic() + timeout
            with selectors.DefaultSelector() as sel:
                sel.register(self.p.stdout, selectors.EVENT_READ)
                while b"\n\n" not in buf:
                    left = end - time.monotonic()
                    if left <= 0 or not sel.select(left):
                        raise TimeoutError
                    chunk = os.read(self.p.stdout.fileno(), 65536)
                    if not chunk:
                        raise EOFError
                    buf += chunk
            return buf.split(b"\n\n")[0].decode()
        except (OSError, EOFError, TimeoutError, ValueError):
            self.close()
            return None


def held():
    """Причина, по которой ускорение сейчас запрещено, или None."""
    if os.path.exists(OFF):
        return "ускорение выключено файлом report-accel.off"
    try:
        if time.time() - os.path.getmtime(HOLD) < HOLD_MAX:
            return "идёт выкат"
    except OSError:
        pass
    return None


def value(path, key):
    with open(path) as f:
        found = [l.split("=", 1)[1].strip() for l in f if l.startswith(key + "=")]
    return found[-1] if found else ""


def version(url):
    try:
        with urllib.request.urlopen(url, timeout=2) as r:
            return json.load(r).get("version")
    except (OSError, ValueError):
        return None


def gate(want):
    """Привести гейт к нужному состоянию. Флаг — в tmpfs контейнера: перезапуск его закрывает."""
    cmd = "touch /run/gate/ready" if want else "rm -f /run/gate/ready"
    try:
        return subprocess.run(["docker", "exec", GATE, "sh", "-c", cmd], timeout=5,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0
    except subprocess.TimeoutExpired:
        return False


def gate_is(url):
    try:
        with urllib.request.urlopen(url, timeout=2) as r:
            return r.status == 204
    except OSError:
        return False


def notify(text):
    path = ENV.get("NOTIFY_SOCKET")
    if path:
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as s:
            s.connect("\0" + path[1:] if path[0] == "@" else path)
            s.send(text.encode())


def recreate():
    print("пересоздаю реплику", flush=True)
    p = subprocess.Popen(["bash", HERE + "/replica.sh"])
    end = time.monotonic() + 900
    while p.poll() is None:
        notify("WATCHDOG=1\nSTATUS=пересоздаётся реплика")
        if time.monotonic() > end:
            p.kill()
        time.sleep(1)
    print("реплика пересоздана" if p.returncode == 0 else f"пересоздание не удалось: код {p.returncode}", flush=True)


def main():
    gate(False)
    if ENV.get("REPLICA_SOURCE_HOST"):  # временная пара баз, replica-test.sh
        host, db, password = ENV["REPLICA_SOURCE_HOST"], ENV["REPLICA_SOURCE_DB"], ENV["REPLICATOR_PASSWORD"]
    else:
        host = value(STATE + "/satellite.net", "PI_IP")
        db = value(WS + "/rpi/db.env", "WALLET_POSTGRES_DB")
        password = value(WS + "/rpi/replicator.env", "REPLICATOR_PASSWORD")
    pc = ENV.get("ACCEL_GATE_URL") or f"http://{value(STATE + '/satellite.net', 'PC_IP')}:18084"
    pi_version = ENV.get("ACCEL_SOURCE_VERSION_URL") or f"http://{host}:18080/report-version"
    source = Psql(f"host={host} dbname={db} user=replicator connect_timeout=3 keepalives_idle=5 keepalives_interval=2 keepalives_count=2", password)
    replica = Psql("user=migrator dbname=wallet_replica")
    server = Psql("user=migrator dbname=postgres")
    tracker, said = Tracker(), None
    notify("READY=1")
    while True:
        notify("WATCHDOG=1")
        stop = held()
        if stop:
            ready, why, action = False, stop, None
            tracker.misses = 2
        else:
            s = source.ask(SOURCE_SQL)
            exists = replica.ask(REPLICA_EXISTS_SQL)
            if exists is None:  # сервер работает, а базы нет: пересоздание оборвалось
                exists = server.ask("select 'f' where not exists (select from pg_database where datname = 'wallet_replica')")
                server.close()
            r = {"exists": False} if exists == "f" else json.loads(replica.ask(REPLICA_SQL) or "null") if exists else None
            ready, why, action = decide(json.loads(s) if s else None, r, (version(pi_version), version(pc + "/version")))
        want, again = tracker.step(time.monotonic(), ready, action)
        if gate_is(pc + "/gate") != want:
            gate(want)
        if why != said:
            print(("гейт открыт: " if want else "гейт закрыт: " if not ready else "") + why, flush=True)
            notify("STATUS=" + why)
            said = why
        if again:
            replica.close()
            recreate()
            said = None
        else:
            notify("WATCHDOG=1")
            time.sleep(INTERVAL)


if __name__ == "__main__":
    if sys.argv[1:] == ["--close"]:
        gate(False)
    else:
        main()
