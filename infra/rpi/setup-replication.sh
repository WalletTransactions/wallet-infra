#!/usr/bin/env bash
# Postgres на Pi как источник живой копии для ПК (спека report-acceleration):
# логическая репликация базы wallet-api, вход только с адреса ПК и только ролью replicator.
#
#   infra/rpi/setup-replication.sh          # настроить; повторный запуск безвреден
#   infra/rpi/setup-replication.sh --off    # закрыть вход, убрать слот и публикацию
#
# Первый запуск перезапускает Postgres: prod недоступен около минуты.
# PC_IP — адрес ПК в Tailscale, по умолчанию адрес этой машины.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"
PC_IP="${PC_IP:-$(tailscale ip -4)}"
PI_IP="$(pi tailscale ip -4)"
for ip in "$PC_IP" "$PI_IP"; do [[ "$ip" =~ ^100\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "не адрес Tailscale: '$ip'"; done
[[ "$PC_IP" != "$PI_IP" ]] || die "адреса ПК и Pi совпали"
DB="$(db_value WALLET_POSTGRES_DB)"
[[ "$DB" =~ ^[a-z_]+$ ]] || die "странное имя базы: '$DB'"

SECRET="$SECRETS/replicator.env"
if [[ ! -s "$SECRET" ]]; then
    (umask 077; printf 'REPLICATOR_PASSWORD=%s\n' "$(openssl rand -hex 24)" > "$SECRET")
fi

# Пароль идёт первой строкой stdin: в аргументах его увидел бы ps.
{
    sed -n 's/^REPLICATOR_PASSWORD=//p' "$SECRET"
    cat <<'REMOTE'
set -euo pipefail
pi_ip=$1 pc_ip=$2 db=$3 mode=$4
dir=/etc/postgresql/17/main; conf=$dir/conf.d/wallet-replication.conf; hba=$dir/pg_hba.conf
cd /
sql() { runuser -u postgres -- psql -X -q -At -v ON_ERROR_STOP=1 "$@"; }

if [[ "$mode" == --off ]]; then
    sed -i '/# wallet-replication$/d' "$hba"
    sql -c 'select pg_reload_conf()' >/dev/null
    sql -c 'select pg_terminate_backend(active_pid) from pg_replication_slots where active' >/dev/null
    sleep 1
    sql -d "$db" -c "select pg_drop_replication_slot(slot_name) from pg_replication_slots where database = '$db'" >/dev/null
    sql -d "$db" -c 'drop publication if exists wallet_replica'
    echo "вход закрыт, слотов: $(sql -c 'select count(*) from pg_replication_slots')"
    exit
fi

# Слотов и отправителей больше одного: первичная копия берёт временные.
cat > "$conf.new" <<CONF
listen_addresses = '127.0.0.1,$pi_ip'
wal_level = logical
max_wal_senders = 4
max_replication_slots = 4
# ПК выключен долго — слот теряется, а карта не переполняется; реплика создаётся заново.
max_slot_wal_keep_size = 1GB
logical_decoding_work_mem = 4MB
# Выключенный ПК не закрывает соединение сам.
wal_sender_timeout = 60s
CONF
mv "$conf.new" "$conf"
chmod 644 "$conf"

sed -i '/# wallet-replication$/d' "$hba"
echo "host $db replicator $pc_ip/32 scram-sha-256 # wallet-replication" >> "$hba"
if [[ "$(sql -c "select count(*) from pg_hba_file_rules where error is not null")" != 0 ]]; then
    sed -i '/# wallet-replication$/d' "$hba"; echo "строка pg_hba не принята" >&2; exit 1
fi

# pg_read_all_data, а не GRANT на таблицы: права в базе попали бы в дампы, и те не
# разворачивались бы там, где роли replicator нет. В другие базы её не пускает pg_hba.
{ echo "\\set pw '$PW'"; cat <<'SQL'
select 'create role replicator' where not exists (select from pg_roles where rolname = 'replicator') \gexec
alter role replicator login replication nosuperuser nocreatedb nocreaterole connection limit 8 password :'pw';
alter role replicator set default_transaction_read_only = on;
grant pg_read_all_data to replicator;
SQL
} | sql
printf 'grant connect on database "%s" to replicator;\n' "$db" | sql

applied() { [[ "$(sql -c "select current_setting('wal_level') || current_setting('max_slot_wal_keep_size') || current_setting('listen_addresses')")" == "logical1GB127.0.0.1,$pi_ip" ]]; }
if ! applied; then
    echo "перезапускаю Postgres"
    systemctl restart postgresql@17-main || true
    if ! applied; then
        mv "$conf" "$conf.rejected"; systemctl restart postgresql@17-main
        echo "Postgres не принял настройки, прежние возвращены" >&2; exit 1
    fi
else
    sql -c 'select pg_reload_conf()' >/dev/null
fi
sql -d "$db" <<'SQL'
select 'create publication wallet_replica for all tables' where not exists (select from pg_publication where pubname = 'wallet_replica') \gexec
SQL
ss -ltnH 'sport = :5432' | awk '{ print "слушает " $4 }'
REMOTE
} | pi "sudo bash -c 'IFS= read -r PW; export PW; exec bash -s -- $PI_IP $PC_IP $DB ${1:-on}'"
[[ "${1:-}" != --off ]] || exit 0

for svc in $SERVICES; do
    service_vars "$svc"
    pi "for i in \$(seq 30); do curl -fs -m 5 -o /dev/null http://127.0.0.1:$PORT/healthz && exit 0; sleep 2; done; exit 1" \
        || die "$svc не отвечает после перезапуска Postgres"
done
echo "готово: сервисы отвечают, публикация wallet_replica есть"
