# Перенос баз prod с Raspberry Pi (Postgres 17) в test (Postgres 16). Подключается через source.

# pi_dump <база> — дамп базы на Pi ролью dumper (только чтение) в stdout.
# Пароль — через stdin, не в аргументах. Нужен infra/rpi/lib.sh.
pi_dump() {
    [[ "$1" =~ ^[a-z_]+$ ]] || die "имя базы: $1"
    db_value DUMPER_POSTGRES_PASSWORD | pi "read -r PGPASSWORD; export PGPASSWORD
        exec pg_dump -h 127.0.0.1 -U '$(db_value DUMPER_POSTGRES_USER)' -Fc --no-publications '$1'"
}

# restore_pg17 <контейнер> <база> — дамп Postgres 17 из stdin в базу контейнера с Postgres 16.
# pg_restore 16 такой архив не читает, поэтому SQL готовит pg_restore 17. Из SQL убирается
# настройка сеанса transaction_timeout: в 16 её нет.
restore_pg17() {
    docker run --rm -i --network none postgres:17 pg_restore --clean --if-exists -f - \
        | sed '/^SET transaction_timeout = /d' \
        | docker exec -i "$1" sh -c 'psql -X -q -1 -v ON_ERROR_STOP=1 -o /dev/null -U "$POSTGRES_USER" -d "$1"' sh "$2"
}
