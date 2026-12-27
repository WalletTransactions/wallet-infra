#!/usr/bin/env bash
# Какие секреты у test те же, что у prod (#147). Сравнивает SHA-256, значения не печатает.
#
#   infra/env/shared-secrets.sh     # код 1 — есть общие
#
# Смотрит ключи *.env с SECRET, TOKEN, PASSWORD, KEY и пароли внутри *_URL. prod — это и
# прежний контур на ПК (prod/), и Raspberry Pi (rpi/). GOOGLE_CLIENT_SECRET общий по
# решению владельца (2026-12-24): печатается, но ошибкой не считается.
set -euo pipefail
exec python3 -I - "${WALLET_SECRETS_DIR:-$HOME/.config/wallet-secrets}" <<'PY'
import hashlib, pathlib, re, sys

root = pathlib.Path(sys.argv[1])
ACCEPTED = {"GOOGLE_CLIENT_SECRET"}
SECRET = re.compile(r"SECRET|TOKEN|PASSWORD|KEY")


def secrets(env):
    out = {}
    for f in sorted((root / env).glob("*.env")):
        for name, value in re.findall(r"^([A-Z][A-Z0-9_]*)=(.+)$", f.read_text(), re.M):
            value = value.strip().strip("'\"")
            if not SECRET.search(name):
                m = re.search(r"://[^:/@\s]+:([^@\s]+)@", value)
                if not m:
                    continue
                value = m[1]
            if len(value) >= 8:
                out.setdefault(hashlib.sha256(value.encode()).digest(), []).append(f"{env}/{f.name}:{name}")
    return out


test, bad = secrets("test"), 0
if not test:
    sys.exit(f"нет секретов test в {root}")
prod = [secrets(e) for e in ("prod", "rpi")]
for digest, where in test.items():
    same = [w for p in prod for w in p.get(digest, [])]
    if not same:
        continue
    ok = all(w.rsplit(":", 1)[1] in ACCEPTED for w in where)
    bad += not ok
    print(("принято:  " if ok else "ОБЩИЙ:    ") + ", ".join(where) + "  =  " + ", ".join(same))
print("общих секретов нет" if not bad else f"общих секретов: {bad}")
sys.exit(1 if bad else 0)
PY
