#!/bin/bash
# Проверяет пересоздание реплики (replica.sh, report-accel.py) на временной паре Postgres 17
# в контейнерах; prod и спутник не трогает. Около двух минут.
#
#   infra/satellite/replica-test.sh
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
N="accel-test-$$"; TMP="$(mktemp -d)"; CTL=""
cleanup() {
    [[ -z "$CTL" ]] || kill "$CTL" 2>/dev/null || true
    docker rm -fv "$N-src" "$N-dst" "$N-gate" >/dev/null 2>&1 || true
    docker network rm "$N" >/dev/null 2>&1 || true
    rm -rf "$TMP"
}
trap cleanup EXIT
fail() { echo "НЕ ПРОШЛО: $*" >&2; tail -20 "$TMP/log" >&2; exit 1; }

docker network create "$N" >/dev/null
export POSTGRES_PASSWORD; POSTGRES_PASSWORD="$(openssl rand -hex 12)"
docker run -d --name "$N-src" --network "$N" -e POSTGRES_PASSWORD -e POSTGRES_USER=migrator postgres:17 \
    -c wal_level=logical -c max_slot_wal_keep_size=32MB -c max_wal_size=64MB >/dev/null
docker run -d --name "$N-dst" --network "$N" -e POSTGRES_PASSWORD -e POSTGRES_USER=migrator postgres:17 >/dev/null
cat > "$TMP/gate.conf" <<'CONF'
server {
    listen 80;
    location = /version { default_type application/json; return 200 '{"version":"1"}'; }
    location = /gate { if (!-f /run/gate/ready) { return 503; } return 204; }
}
CONF
docker create --name "$N-gate" --tmpfs /run/gate -p 127.0.0.1::80 nginx:1.30.9-alpine >/dev/null
docker cp -q "$TMP/gate.conf" "$N-gate:/etc/nginx/conf.d/default.conf"
docker start "$N-gate" >/dev/null
URL="http://$(docker port "$N-gate" 80 | head -1)"

src() { docker exec -i "$N-src" psql -XAtq -v ON_ERROR_STOP=1 -h 127.0.0.1 -U migrator "$@"; }
dst() { docker exec -i "$N-dst" psql -XAtq -v ON_ERROR_STOP=1 -h 127.0.0.1 -U migrator -d wallet_replica "$@"; }
for c in src dst; do
    for _ in $(seq 60); do docker exec "$N-$c" pg_isready -q -h 127.0.0.1 && break; sleep 0.5; done
done
export REPLICATOR_PASSWORD; REPLICATOR_PASSWORD="$(openssl rand -hex 12)"
fill() { # <база> <номер изменения>
    src -d postgres -c "create database $1"
    src -d "$1" <<SQL
create table schema_migrations(version bigint primary key, dirty boolean not null);
insert into schema_migrations values (1, false);
create table change_stream(id uuid primary key, seq bigint not null);
insert into change_stream values ('00000000-0000-0000-0000-000000000001', $2);
create table operation(id int primary key, seq bigint not null, note text);
insert into operation select g, g, 'x' from generate_series(1, $2) g;
create publication wallet_replica for all tables;
SQL
}
printf "create role replicator login replication password '%s'; grant pg_read_all_data to replicator;\n" "$REPLICATOR_PASSWORD" | src -d postgres
fill app 100

export REPLICA_SOURCE_HOST="$N-src" REPLICA_SOURCE_DB=app REPLICA_READER_PASSWORD=reader REPLICA_CONTAINER="$N-dst"
export REPLICA_REPORT_CONTAINER="" ACCEL_GATE_CONTAINER="$N-gate" ACCEL_GATE_URL="$URL" ACCEL_SOURCE_VERSION_URL="$URL/version"
export ACCEL_INTERVAL=1 ACCEL_STUCK=12 WALLET_STATE_ROOT="$TMP/state"
mkdir -p "$TMP/state/prod"
python3 "$HERE/report-accel.py" > "$TMP/log" 2>&1 &
CTL=$!

gate() { curl -s -m 3 -o /dev/null -w '%{http_code}' "$URL/gate" || true; }
made() { grep -c '^реплика пересоздана' "$TMP/log" || true; }
until_gate() { for _ in $(seq 240); do [[ "$(gate)" == "$1" ]] && return; sleep 0.25; done; fail "$2: гейт не стал $1"; }
# recovered <сколько раз пересоздана> <что проверяли> — гейт открыт, данные равны источнику.
recovered() {
    for _ in $(seq 240); do [[ "$(made)" == "$1" ]] && break; sleep 0.25; done
    [[ "$(made)" == "$1" ]] || fail "$2: пересозданий $(made), а нужно $1"
    until_gate 204 "$2"
    local q="select count(*), max(seq), md5(string_agg(o::text, ',' order by id)) from operation o"
    [[ "$(src -d app -c "$q")" == "$(dst -c "$q")" ]] || fail "$2: данные разошлись"
    [[ "$(src -d app -c 'select count(*) from pg_replication_slots')" == 1 ]] || fail "$2: слот на источнике не один"
    echo "прошло: $2"
}
add() { src -d app -c "begin; insert into operation values ($1, $1, 'new'); update change_stream set seq = $1; commit"; }

recovered 1 "реплики нет — создана"
add 101; sleep 2
recovered 1 "новая запись доехала без пересоздания"

touch "$TMP/state/prod/report-accel.hold"; until_gate 503 "выкат"
src -d app -c "alter table operation add column extra int default 7; update schema_migrations set version = 2"
sleep 3; [[ "$(made)" == 1 ]] || fail "во время выката реплика не должна пересоздаваться"
rm "$TMP/state/prod/report-accel.hold"
recovered 2 "миграция при выкате: после него реплика с новой схемой"
touch -d '-31 min' "$TMP/state/prod/report-accel.hold"; sleep 3
[[ "$(gate)" == 204 ]] || fail "забытый файл выката не должен действовать"
echo "прошло: забытый файл выката не действует"

docker network disconnect "$N" "$N-dst"; until_gate 503 "обрыв сети"
src -d app -c "create table junk(t text)"
for _ in 1 2 3 4 5; do src -d app -c "insert into junk select repeat(md5(g::text), 30) from generate_series(1, 30000) g; select pg_switch_wal(); checkpoint" >/dev/null; done
[[ "$(src -d app -c 'select wal_status from pg_replication_slots')" == lost ]] || fail "слот не потерялся, проверка негодная"
src -d app -c "drop table junk"; add 102
docker network connect "$N" "$N-dst"
recovered 3 "слот потерян за долгое отключение"

dst -c "insert into operation values (103, 0, 'конфликт')"; add 103
recovered 4 "ошибка применения: реплика отстала и пересоздана"

fill app_new 50
src -d postgres -c "select pg_terminate_backend(pid) from pg_stat_activity where datname in ('app', 'app_new')" >/dev/null
for _ in $(seq 20); do src -d app -c "select pg_drop_replication_slot(slot_name) from pg_replication_slots" >/dev/null 2>&1 && break; sleep 0.3; src -d postgres -c "select pg_terminate_backend(active_pid) from pg_replication_slots where active" >/dev/null; done
src -d postgres -c "select pg_terminate_backend(pid) from pg_stat_activity where datname in ('app', 'app_new')" -c "alter database app rename to app_before" -c "alter database app_new rename to app" >/dev/null
recovered 5 "источник восстановлен из старого дампа"
echo "все случаи прошли"
