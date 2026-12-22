#!/usr/bin/env bash
# Суточный дамп баз prod НА Pi (служба wallet-backup, таймер раз в сутки).
# Каталог <BACKUP_DIR>/<время>/ появляется целиком или не появляется вовсе.
# Роль dumper — pg_read_all_data, писать не может. ПК забирает копии сам (prod-backup).
set -euo pipefail
: "${BACKUP_DIR:?}" "${BACKUP_KEEP:?}" "${BACKUP_DBS:?}" "${PGUSER:?}" "${PGPASSWORD:?}"
export PGHOST=127.0.0.1

rm -rf "$BACKUP_DIR"/.partial.*
stamp="$(date +%Y%m%dT%H%M%S)"
tmp="$BACKUP_DIR/.partial.$stamp"
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp"
for db in $BACKUP_DBS; do
    # Публикация — настройка сервера (setup-replication.sh), а не данные.
    pg_dump -Fc --no-owner --no-publications -f "$tmp/$db.dump" "$db"
    pg_restore -l "$tmp/$db.dump" >/dev/null
done
(cd "$tmp" && sha256sum ./*.dump > SHA256SUMS)
sync -f "$tmp/SHA256SUMS"
mv "$tmp" "$BACKUP_DIR/$stamp"

# Ротация — только после удачного дампа: серия неудач не съест последние копии.
ls -1d "$BACKUP_DIR"/2* | sort | head -n "-$BACKUP_KEEP" | xargs -r rm -rf --
echo "готово: $BACKUP_DIR/$stamp ($(du -sh "$BACKUP_DIR/$stamp" | cut -f1)), копий: $(ls -1d "$BACKUP_DIR"/2* | wc -l)"
