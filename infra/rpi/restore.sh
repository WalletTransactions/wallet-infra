#!/usr/bin/env bash
# Восстанавливает базы prod на Pi из копии на ПК (спека prod-backup).
#
#   infra/rpi/restore.sh <каталог копии>                      # только показать, что будет
#   infra/rpi/restore.sh <каталог копии> --confirm <время>    # восстановить
#
# Порядок: дамп разворачивается в соседние базы <база>_restore → сервисы остановлены →
# дамп текущего состояния на Pi → базы меняются именами одной транзакцией → запуск.
# EXPECT_FINGERPRINT=<файл> — сверить развёрнутое с отпечатком источника (fingerprint.sql)
# до остановки сервисов; расхождение — Pi не меняется (move-prod.sh).
# Прежние базы остаются как <база>_before_restore до следующего восстановления.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"
source "$HERE/../env/dump-crypt.sh"

DIR="${1:?каталог копии, например /run/media/ivan/DATA/wallet-backups/rpi/<время>}"
STAMP="$(basename "$DIR")"
[[ "$STAMP" =~ ^[0-9]{8}T[0-9]{6}$ ]] || die "имя каталога должно быть временем дампа: $STAMP"
STAGE="" PLAIN_TMP=""
trap 'rm -rf ${STAGE:+"$STAGE"} ${PLAIN_TMP:+"$PLAIN_TMP"}' EXIT
dump_plain_dir "$DIR" || die "копия не расшифрована"; DIR="$PLAIN"
(cd "$DIR" && sha256sum --quiet -c SHA256SUMS) || die "контрольная сумма не сошлась"
DBS="$(db_value AUTH_POSTGRES_DB) $(db_value WALLET_POSTGRES_DB) $(db_value TELEGRAM_POSTGRES_DB)"
for db in $DBS; do
    [[ "$db" =~ ^[a-z_]+$ && -s "$DIR/$db.dump" ]] || die "в копии нет $db.dump"
done

taken="$(date -d "${STAMP:0:8} ${STAMP:9:2}:${STAMP:11:2}:${STAMP:13:2}" +%s)"
cat <<TEXT
Дамп: $STAMP, возраст $(( ($(date +%s) - taken) / 3600 )) ч.
ВНИМАНИЕ: всё, что записано после дампа, пропадёт с сервера. Телефоны при следующем
синке увидят, что они новее сервера, перечитают всё заново и УДАЛЯТ у себя
отправленные операции новее дампа. Перед восстановлением снимается дамп текущего состояния.
TEXT
if [[ "${2:-}" != "--confirm" || "${3:-}" != "$STAMP" ]]; then
    echo "Ничего не изменено. Чтобы восстановить: --confirm $STAMP"
    exit 2
fi

STAGE="$(mktemp -d)"
cp "$HERE/fingerprint.sql" "$STAGE/"
[[ -z "${EXPECT_FINGERPRINT:-}" ]] || cp "$EXPECT_FINGERPRINT" "$STAGE/expected"
tar -c -C "$DIR" $(printf '%s.dump ' $DBS) -C "$STAGE" . | pi 'rm -rf ~/stage-restore; mkdir -m 700 ~/stage-restore; tar -x -C ~/stage-restore'
pi "sudo bash -s -- \"\$HOME/stage-restore\" $DBS" <<'REMOTE'
set -euo pipefail
stage=$1; shift; dbs=("$@"); cd /
stopped=()
finish() {
    rc=$?
    rm -rf "$stage"
    [[ ${#stopped[@]} -eq 0 ]] || systemctl start "${stopped[@]}" || rc=1
    exit $rc
}
trap finish EXIT
sql() { runuser -u postgres -- psql -X -q -v ON_ERROR_STOP=1 "$@"; }

for db in "${dbs[@]}"; do
    echo "== $db: разворачиваю рядом"
    sql -c "drop database if exists ${db}_restore"
    sql -v db="$db" -v new="${db}_restore" <<'SQL'
select format('create database %I owner %I template template0', :'new', r.rolname)
  from pg_database d join pg_roles r on r.oid = d.datdba where d.datname = :'db' \gexec
select format('revoke all on database %I from public', :'new') \gexec
select format('grant %s on database %I to %s', a.privilege_type, :'new',
              case when a.grantee = 0 then 'public' else quote_ident(a.grantee::regrole::text) end)
  from pg_database d, aclexplode(d.datacl) a where d.datname = :'db' \gexec
SQL
    # От суперпользователя и без --no-owner: владельцы и права берутся из дампа.
    runuser -u postgres -- pg_restore --exit-on-error -d "${db}_restore" < "$stage/$db.dump"
    sql -d "${db}_restore" -c analyze
done

if [[ -f "$stage/expected" ]]; then
    for db in "${dbs[@]}"; do echo "# $db"; sql -d "${db}_restore" < "$stage/fingerprint.sql"; done > "$stage/actual"
    if ! diff "$stage/expected" "$stage/actual"; then
        echo "СВЕРКА НЕ СОШЛАСЬ (< источник, > Pi) — базы не заменены" >&2
        exit 1
    fi
    echo "== сверка сошлась: $(wc -l < "$stage/actual") строк отпечатка"
fi

for unit in wallet-gateway wallet-telegram wallet-mcp wallet-report wallet-api wallet-google-auth; do
    # Включённые, а не работающие: после аварии службы могут уже стоять, а в конце нужны все.
    ! systemctl is-enabled -q "$unit" 2>/dev/null || stopped=("$unit" "${stopped[@]}")
done
echo "== останавливаю: ${stopped[*]}"
[[ ${#stopped[@]} -eq 0 ]] || systemctl stop "${stopped[@]}"
echo "== дамп текущего состояния"
systemctl start wallet-backup.service
journalctl -u wallet-backup -n 20 -o cat --no-pager | grep готово | tail -1

for db in "${dbs[@]}"; do sql -c "drop database if exists ${db}_before_restore"; done
# Слот реплики привязан к прежней базе и не дал бы её потом удалить. ПК, не найдя
# слота, закроет у себя отчёты и создаст реплику заново (report-acceleration).
for db in "${dbs[@]}"; do
    [[ "$(sql -At -d "$db" -c "select count(*) from pg_publication where pubname = 'wallet_replica'")" == 0 ]] \
        || sql -d "${db}_restore" -c 'create publication wallet_replica for all tables'
    sql -o /dev/null -c "select pg_terminate_backend(active_pid) from pg_replication_slots where database = '$db' and active"
    for _ in $(seq 10); do
        sql -o /dev/null -c "select pg_drop_replication_slot(slot_name) from pg_replication_slots where database = '$db'" 2>/dev/null && break
        sleep 0.5
    done
done
{
    echo 'begin;'
    for db in "${dbs[@]}"; do
        echo "select pg_terminate_backend(pid) from pg_stat_activity where datname in ('$db', '${db}_restore');"
        echo "alter database $db rename to ${db}_before_restore; alter database ${db}_restore rename to $db;"
    done
    echo 'commit;'
} | sql -o /dev/null
echo "== базы заменены, запускаю сервисы"
REMOTE

for svc in $SERVICES; do
    service_vars "$svc"
    pi "systemctl is-enabled -q $UNIT 2>/dev/null || exit 0
        for i in \$(seq 30); do curl -fs -m 5 -o /dev/null http://127.0.0.1:$PORT/healthz && { echo '$svc: работает'; exit 0; }; sleep 2; done
        echo '$svc: не отвечает' >&2; exit 1"
done
echo "готово: Pi работает на данных $STAMP"
