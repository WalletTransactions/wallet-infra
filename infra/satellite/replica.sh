#!/bin/bash
# Создаёт заново реплику базы wallet-api с Pi в Postgres спутника (спека report-acceleration).
# Безвреден для prod: на Pi меняется только слот репликации. Обычно его вызывает
# контроллер report-accel.py; руками — чтобы пересоздать реплику немедленно.
#
#   infra/satellite/replica.sh
#
# Источник настраивает infra/rpi/setup-replication.sh. REPLICA_* — для проверок на
# временной паре баз (replica-test.sh).
set -euo pipefail
WS="${WALLET_SECRETS_ROOT:-$HOME/.config/wallet-secrets}"
STATE="${WALLET_STATE_ROOT:-$HOME/.local/state/wallet-envs}/prod"
die() { echo "ошибка: $*" >&2; exit 1; }
value() { sed -n "s/^$2=//p" "$1" | tail -n1; }

if [[ -z "${REPLICA_SOURCE_HOST:-}" ]]; then
    REPLICA_SOURCE_HOST="$(value "$STATE/satellite.net" PI_IP)"
    REPLICA_SOURCE_DB="$(value "$WS/rpi/db.env" WALLET_POSTGRES_DB)"
    REPLICATOR_PASSWORD="$(value "$WS/rpi/replicator.env" REPLICATOR_PASSWORD)"
    REPLICA_READER_PASSWORD="$(value "$WS/prod/db.env" READER_POSTGRES_PASSWORD)"
fi
C="${REPLICA_CONTAINER:-wallet-satellite-db-1}"
REPORT="${REPLICA_REPORT_CONTAINER-wallet-satellite-wallet-report-1}"
export REPLICA_SOURCE_HOST REPLICA_SOURCE_DB REPLICATOR_PASSWORD REPLICA_READER_PASSWORD
for v in REPLICA_SOURCE_HOST REPLICA_SOURCE_DB REPLICATOR_PASSWORD REPLICA_READER_PASSWORD; do
    [[ -n "${!v}" ]] || die "не задано: $v"
done
for v in "$REPLICA_SOURCE_DB" "$REPLICATOR_PASSWORD"; do [[ "$v" =~ ^[A-Za-z0-9_]+$ ]] || die "недопустимые символы в имени базы или пароле"; done

exec 9>"${XDG_RUNTIME_DIR:-/tmp}/wallet-replica-$C.lock"
flock -n 9 || die "реплика уже пересоздаётся"

# Пароли — только через окружение контейнера и stdin.
in_db() { docker exec -i -e REPLICA_SOURCE_HOST -e REPLICA_SOURCE_DB -e REPLICATOR_PASSWORD -e REPLICA_READER_PASSWORD "$C" bash -c "$1"; }
start=$SECONDS

echo "== прежняя реплика и слот"
in_db 'set -euo pipefail
export PGOPTIONS="-c client_min_messages=warning"
local() { psql -X -q -At -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" "$@"; }
source() { PGPASSWORD="$REPLICATOR_PASSWORD" psql -X -q -At -v ON_ERROR_STOP=1 "host=$REPLICA_SOURCE_HOST user=replicator dbname=$REPLICA_SOURCE_DB connect_timeout=5" "$@"; }
source -c "select 1" >/dev/null
if [[ "$(local -d postgres -c "select count(*) from pg_subscription s join pg_database d on d.oid = subdbid where datname = \$\$wallet_replica\$\$ and subname = \$\$wallet_replica\$\$")" == 1 ]]; then
    # Слот снимается отдельно: Pi могла его уже потерять, и DROP SUBSCRIPTION упал бы.
    local -d wallet_replica -c "alter subscription wallet_replica disable" -c "alter subscription wallet_replica set (slot_name = none)" -c "drop subscription wallet_replica"
fi
source -c "select pg_terminate_backend(active_pid) from pg_replication_slots where active and database = current_database()" >/dev/null
for i in $(seq 20); do
    [[ "$(source -c "select count(*) from pg_replication_slots where active and database = current_database()")" == 0 ]] && break; sleep 0.5
done
source -c "select pg_drop_replication_slot(slot_name) from pg_replication_slots where database = current_database()" >/dev/null
local -d postgres -c "drop database if exists wallet_replica with (force)" -c "create database wallet_replica template template0"
psql -X -q -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d wallet_replica -v p="$REPLICA_READER_PASSWORD" <<SQL
select \$\$create role wallet_reader\$\$ where not exists (select from pg_roles where rolname = \$\$wallet_reader\$\$) \gexec
alter role wallet_reader login password :'"'p'"';
alter role wallet_reader set default_transaction_read_only = on;
revoke all on database wallet_replica from public;
grant connect on database wallet_replica to wallet_reader;
SQL'

echo "== схема"
in_db 'set -euo pipefail
# Версия схемы запоминается отдельно и до дампа: schema_migrations сама реплицируется, и после
# миграции на Pi номер здесь стал бы новым при старых таблицах.
version="$(PGPASSWORD="$REPLICATOR_PASSWORD" psql -XAtq -v ON_ERROR_STOP=1 -h "$REPLICA_SOURCE_HOST" -U replicator -d "$REPLICA_SOURCE_DB" -c "select max(version) from schema_migrations")"
PGPASSWORD="$REPLICATOR_PASSWORD" pg_dump -h "$REPLICA_SOURCE_HOST" -U replicator -d "$REPLICA_SOURCE_DB" --schema-only --no-owner --no-privileges --no-publications --exclude-extension=pg_stat_statements \
    | psql -X -q -o /dev/null -v ON_ERROR_STOP=1 -1 -U "$POSTGRES_USER" -d wallet_replica
psql -X -q -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d wallet_replica <<SQL
create schema replica;
create table replica.info as select $version::bigint as schema_version;
grant usage on schema public to wallet_reader;
grant select on all tables in schema public to wallet_reader;
create subscription wallet_replica
    connection \$\$host=$REPLICA_SOURCE_HOST dbname=$REPLICA_SOURCE_DB user=replicator password=$REPLICATOR_PASSWORD connect_timeout=5 keepalives_idle=10 keepalives_interval=5 keepalives_count=3\$\$
    publication wallet_replica with (slot_name = wallet_replica);
SQL' 2>&1 | grep -v 'created replication slot' || true

echo "== копия таблиц"
in_db 'set -euo pipefail
q() { psql -X -q -At -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d wallet_replica "$@"; }
[[ "$(q -c "select count(*) from pg_subscription_rel")" -gt 0 ]] || { echo "подписка не создана" >&2; exit 1; }
for i in $(seq 600); do
    left="$(q -c "select count(*) from pg_subscription_rel where srsubstate <> \$\$r\$\$")"
    [[ "$left" == 0 ]] && { q -c analyze; echo "таблиц: $(q -c "select count(*) from pg_subscription_rel")"; exit 0; }
    sleep 1
done
echo "за 10 минут осталось таблиц: $left" >&2; exit 1'

# Кэш отчётов держится на номерах изменений, а у новой копии они могут повториться.
[[ -z "$REPORT" ]] || ! docker inspect "$REPORT" >/dev/null 2>&1 || docker restart "$REPORT" >/dev/null
echo "реплика готова за $((SECONDS - start)) с"
