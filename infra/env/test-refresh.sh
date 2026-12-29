#!/bin/bash
# Перезаливка данных test из prod (design D9, спека test-data-refresh; job
# env-test-refresh). Ручная операция: обычный test живёт на своих данных.
#
# Использование:
#   infra/env/test-refresh.sh
#
# Порядок (под блокировкой test — выкат в test ждёт окончания):
#   1. stop всех сервисов test, кроме db и redis (никто не пишет в базы);
#   2. базы auth, wallet, telegram, ai в test — DROP ... WITH (FORCE), затем
#      init-db.sh (идемпотентно) создаёт их пустыми с владельцем и правами,
#      как на свежем томе. Не pg_restore --clean поверх старой базы: объекты
#      миграций test, которых ещё нет в prod, остались бы, и накат ниже упал
#      бы на «already exists»;
#   3. pg_dump -Fc каждой базы prod ролью dumper (pg_read_all_data — ни одной
#      записи в prod) потоком в pg_restore --clean --if-exists базы test.
#      Без файла на диске: персональные данные prod не остаются в каталоге
#      дампов;
#   4. миграции test из образов, выкатанных в test (схема test новее prod —
#      её миграции накатываются поверх);
#   5. вычистка всего, что принадлежит prod: TRUNCATE telegram_links (auth),
#      tg_link и tg_update_offset (telegram), ledger_invite (wallet); FLUSHALL
#      Redis test — все сессии и refresh-токены. Хеши паролей prod заменяются
#      тестовыми из <секреты test>/*-user.json (test-logins.sh);
#   6. up.sh test.
#
# Упало посреди — сервисы test остаются остановленными (данные могли
# частично смениться); повторный запуск начинает с шага 1.
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
source "$(dirname "${BASH_SOURCE[0]}")/test-logins.sh"

BASES=(auth wallet telegram ai)

# --- prod: только чтение -----------------------------------------------
env_init prod
env_check_secrets
env_check_tags
if env_prod_on_pi; then
    # auth, wallet, telegram — с Pi, ai — из спутника; оба на Postgres 17.
    source "$WALLET_INFRA_DIR/infra/rpi/lib.sh"
    source "$WALLET_INFRA_DIR/infra/env/pg-transfer.sh"
    pi_do ping || die "Pi недоступна"
    from_pi=1
    prod_db="$(docker ps -q --filter label=com.docker.compose.project=wallet-satellite \
        --filter label=com.docker.compose.service=db)"
else
    from_pi=0
    prod_db="$(env_compose ps -q db)"
fi
[[ -n "$prod_db" ]] || die "db контура prod не запущена"
set -a
# shellcheck disable=SC1091
source "$SECRETS_DIR/db.env"
set +a
dump_user="${DUMPER_POSTGRES_USER:?в db.env prod нет DUMPER_POSTGRES_USER}"
dump_pw="${DUMPER_POSTGRES_PASSWORD:?в db.env prod нет DUMPER_POSTGRES_PASSWORD}"
declare -A prod_name
for base in "${BASES[@]}"; do
    v="${base^^}_POSTGRES_DB"
    prod_name[$base]="${!v:?в db.env prod не задан $v}"
done

# --- test ----------------------------------------------------------------
env_init test
env_check_secrets
env_check_tags
env_lock
set -a
# shellcheck disable=SC1091
source "$SECRETS_DIR/db.env"
set +a
test_db="$(env_compose ps -q db)"
[[ -n "$test_db" ]] || die "db контура test не запущена — сначала infra/env/up.sh test"
[[ "$test_db" != "$prod_db" ]] || die "db test и prod — один контейнер?"

# До остановки сервисов: ошибка в файлах входов не должна оставить test лежать.
logins_sql="$(test_logins_sql "$SECRETS_DIR")" || exit 1

trap 'echo "ОШИБКА: перезаливка прервана — сервисы test остановлены; повторите test-refresh.sh" >&2' ERR

echo "==> [test] остановка сервисов (кроме db и redis)"
mapfile -t services < <(env_compose config --services | grep -vxE 'db|redis')
env_compose stop "${services[@]}"

# tpsql <база> [аргументы psql...] — psql суперпользователем в db test, SQL из stdin.
tpsql() {
    local db="$1"
    shift
    docker exec -i "$test_db" sh -c 'db="$1"; shift; psql -v ON_ERROR_STOP=1 -q -U "$POSTGRES_USER" -d "$db" "$@"' sh "$db" "$@"
}

# Права уровня базы (GRANT ... ON DATABASE) не входят в pg_dump без --create
# и пропадают вместе с DROP DATABASE. Часть их выдаёт init-db.sh, часть —
# миграции (wallet-api 000002: CONNECT для wallet_reader), а миграции,
# версия которых пришла из дампа prod, заново не выполняются. Поэтому
# снимаем их с базы test до DROP и возвращаем после восстановления.
declare -A test_name db_grants
for base in "${BASES[@]}"; do
    v="${base^^}_POSTGRES_DB"
    test_name[$base]="${!v:?в db.env test не задан $v}"
    db_grants[$base]="$(tpsql postgres -tA -v db="${test_name[$base]}" <<'SQL'
SELECT format('GRANT %s ON DATABASE %I TO %I;', a.privilege_type, d.datname, r.rolname)
FROM pg_database d, aclexplode(d.datacl) a JOIN pg_roles r ON r.oid = a.grantee
WHERE d.datname = :'db';
SQL
)"
    echo "==> [test] пересоздаю базу ${test_name[$base]}"
    tpsql postgres <<<"DROP DATABASE IF EXISTS \"${test_name[$base]}\" WITH (FORCE);"
done
docker exec "$test_db" sh /docker-entrypoint-initdb.d/init-db.sh >/dev/null

for base in "${BASES[@]}"; do
    echo "==> prod ${prod_name[$base]} → test ${test_name[$base]}"
    if [[ $from_pi == 1 ]]; then
        if [[ "$base" == ai ]]; then
            PGPASSWORD="$dump_pw" docker exec -e PGPASSWORD "$prod_db" \
                pg_dump -h 127.0.0.1 -U "$dump_user" -d "${prod_name[$base]}" -Fc
        else
            pi_dump "$(db_value "${base^^}_POSTGRES_DB")"
        fi | restore_pg17 "$test_db" "${test_name[$base]}"
        tpsql postgres <<<"${db_grants[$base]}"
        continue
    fi
    # Пароль dumper — через окружение docker exec (-e без значения).
    PGPASSWORD="$dump_pw" docker exec -e PGPASSWORD "$prod_db" \
        pg_dump -h 127.0.0.1 -U "$dump_user" -d "${prod_name[$base]}" -Fc \
    | docker exec -i "$test_db" sh -c \
        'pg_restore -U "$POSTGRES_USER" -d "$1" --clean --if-exists --exit-on-error --single-transaction' \
        sh "${test_name[$base]}"
    tpsql postgres <<<"${db_grants[$base]}"
done

for base in "${BASES[@]}"; do
    bash "$WALLET_INFRA_DIR/infra/env/migrate.sh" test "$base"
done

echo "==> [test] вычистка привязок Telegram, приглашений, паролей prod и сессий"
tpsql "${test_name[auth]}" <<<"TRUNCATE telegram_links;"
tpsql "${test_name[auth]}" <<<"$logins_sql"
tpsql "${test_name[wallet]}" <<<"TRUNCATE ledger_invite;"
tpsql "${test_name[telegram]}" <<<"TRUNCATE tg_link, tg_update_offset;"
env_redis_admin FLUSHALL >/dev/null

trap - ERR
bash "$WALLET_INFRA_DIR/infra/env/up.sh" test
log_history test-refresh - - ok
echo "==> [test] перезалит из prod"
