#!/usr/bin/env bash
# Бэкап баз контура rpi на ПК: pg_dump ролью dumper (pg_read_all_data, только чтение)
# запускается НА Pi по ssh, поток дампа идёт в файл на ПК. Postgres остаётся на
# loopback, наружу (в tailnet) не открывается. Пароль роли — через stdin, не в аргументах.
#
#   infra/rpi/backup.sh            # дампы в $DEST/<дата-время>/{google_auth,wallet_api,wallet_telegram}.dump
#
# /etc/wallet НЕ копируется: env-файлы воспроизводятся на ПК из
# ~/.config/wallet-secrets/rpi/ (build/make-env.sh) и infra/rpi/install.sh.
# Хранятся последние KEEP каталогов (по умолчанию 14). Проверка, что дамп
# разворачивается: infra/rpi/restore-check.sh <каталог>.
set -euo pipefail
umask 077

PI="${PI:-ivan@rpi1.tail5afb65.ts.net}"
PI_KEY="${PI_KEY:-$HOME/.ssh/id_ed25519_rpi1}"
SECRETS="${SECRETS:-$HOME/.config/wallet-secrets/rpi}"
DEST="${DEST:-/run/media/ivan/DATA/Backup/rpi}"
KEEP="${KEEP:-14}"

get() { grep -E "^$1=" "$SECRETS/db.env" | head -n1 | cut -d= -f2-; }
DUMPER="$(get DUMPER_POSTGRES_USER)"
PASS="$(get DUMPER_POSTGRES_PASSWORD)"
DBS="$(get AUTH_POSTGRES_DB) $(get WALLET_POSTGRES_DB) $(get TELEGRAM_POSTGRES_DB)"

OUT="$DEST/$(date +%Y-%m-%d_%H%M%S)"
mkdir -p "$OUT"
trap 'rc=$?; [ $rc -eq 0 ] || { echo "бэкап не удался, удаляю неполный $OUT" >&2; rm -rf "$OUT"; }' EXIT

for db in $DBS; do
    printf '%s\n' "$PASS" | ssh -i "$PI_KEY" -o BatchMode=yes "$PI" \
        "read -r PGPASSWORD; export PGPASSWORD; pg_dump -h 127.0.0.1 -U $DUMPER -Fc --no-owner $db" > "$OUT/$db.dump"
    [ -s "$OUT/$db.dump" ] || { echo "пустой дамп $db" >&2; exit 1; }
    echo "$db: $(du -h "$OUT/$db.dump" | cut -f1)"
done
(cd "$OUT" && sha256sum ./*.dump > SHA256SUMS)

# ротация: оставить KEEP последних
ls -1d "$DEST"/20* 2>/dev/null | head -n -"$KEEP" | xargs -r rm -rf
echo "готово: $OUT"
