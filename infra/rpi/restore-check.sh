#!/usr/bin/env bash
# Проверка бэкапа контура rpi: каждый дамп разворачивается во временный Postgres 17
# (контейнер, который удаляется сам) и печатаются число таблиц и операций. Бэкап, который
# ни разу не разворачивали, бэкапом не считается.
#
#   infra/rpi/restore-check.sh [каталог копии]   # по умолчанию последняя в wallet-backups/rpi
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../env/dump-crypt.sh"

ROOT="${WALLET_BACKUP_DIR:-/run/media/ivan/DATA/wallet-backups}/rpi"
DIR="${1:-$(ls -1d "$ROOT"/2* | sort | tail -n 1)}"
echo "копия: $DIR"
IMAGE="${PG_IMAGE:-postgres:17}"   # версия сервера на Pi — 17; pg_restore старее дамп не прочтёт (нужен bash — не alpine)

PLAIN_TMP=""; trap '[[ -z "$PLAIN_TMP" ]] || rm -rf "$PLAIN_TMP"' EXIT
dump_plain_dir "$DIR"; DIR="$PLAIN"   # зашифрованная копия — расшифровать в память
(cd "$DIR" && sha256sum -c SHA256SUMS)

docker run --rm --network none -v "$DIR:/dumps:ro" -e POSTGRES_PASSWORD=check "$IMAGE" bash -c '
    set -e
    docker-entrypoint.sh postgres >/dev/null 2>&1 &
    for i in $(seq 1 60); do pg_isready -q -h 127.0.0.1 -U postgres && break; sleep 1; done
    # роли, на которые ссылаются GRANT в дампах; на настоящей Pi их создаёт установка контура
    # (роли и базы) до pg_restore — здесь воспроизводим то же, а не отключаем права ключом -x
    for r in google_auth wallet_api wallet_telegram wallet_reader dumper migrator; do
        psql -U postgres -q -c "create role $r"
    done
    for f in /dumps/*.dump; do
        db=$(basename "$f" .dump)
        createdb -U postgres "$db"
        pg_restore -U postgres -d "$db" --no-owner --exit-on-error "$f"
        tables=$(psql -U postgres -d "$db" -Atc "select count(*) from information_schema.tables where table_schema=\$\$public\$\$ and table_type=\$\$BASE TABLE\$\$")
        ops=""
        [ -z "$(psql -U postgres -d "$db" -Atc "select to_regclass(\$\$public.operation\$\$)")" ] \
            || ops=", операций $(psql -U postgres -d "$db" -Atc "select count(*) from public.operation")"
        echo "$db: таблиц $tables$ops"
    done
' 2>&1 | grep -v -E "^(Initializing|The files|fixing|selecting|creating|performing|syncing|Success|initdb|WARNING|You can|    pg_ctl|ok$|$)"
