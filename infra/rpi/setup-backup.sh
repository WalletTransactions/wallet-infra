#!/usr/bin/env bash
# Ставит на Pi суточный бэкап (спека prod-backup): служба и таймер wallet-backup,
# дампы в /var/backups/wallet, 7 последних. Повторный запуск обновляет файлы.
# Ещё создаёт ключ, которым ПК забирает копии (infra/env/pi-backup-pull.sh): на Pi он
# ограничен скриптом backup/serve.sh — только список и чтение дампов.
#
#   infra/rpi/setup-backup.sh
set -euo pipefail
umask 077
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
cp "$HERE"/backup/wallet-backup.{sh,service,timer} "$HERE/backup/serve.sh" "$TMP/"

KEYS="$SECRETS/backup"
make_pi_key "$KEYS" pi-backup wallet-backup-pull
cat > "$TMP/backup.env" <<ENV
BACKUP_DIR=/var/backups/wallet
BACKUP_KEEP=7
BACKUP_DBS="$(db_value AUTH_POSTGRES_DB) $(db_value WALLET_POSTGRES_DB) $(db_value TELEGRAM_POSTGRES_DB)"
PGUSER=$(db_value DUMPER_POSTGRES_USER)
PGPASSWORD=$(db_value DUMPER_POSTGRES_PASSWORD)
ENV
tar -C "$TMP" -c --owner=0 --group=0 . | pi 'set -euo pipefail
    rm -rf ~/stage-backup; mkdir -m 700 ~/stage-backup; cd ~/stage-backup; tar -x
    id wallet-backup >/dev/null 2>&1 || sudo useradd --system --no-create-home --shell /usr/sbin/nologin wallet-backup
    sudo install -d -m 755 /opt/wallet/backup /etc/wallet
    sudo install -d -m 750 -o wallet-backup -g ivan /var/backups/wallet
    sudo install -m 755 wallet-backup.sh /opt/wallet/backup/wallet-backup.sh
    sudo install -m 755 serve.sh /opt/wallet/backup/serve.sh
    sudo install -m 600 -o root -g root backup.env /etc/wallet/backup.env
    sudo install -m 644 wallet-backup.service wallet-backup.timer /etc/systemd/system/
    cd ~; rm -rf ~/stage-backup
    sudo systemctl daemon-reload
    sudo systemctl enable --now wallet-backup.timer
    systemctl list-timers wallet-backup.timer --no-pager | head -2'
# Ключ — после serve.sh: до него команде нечего выполнять.
printf 'restrict,command="/opt/wallet/backup/serve.sh" %s\n' "$(cat "$KEYS/id_ed25519.pub")" \
    | pi "$(authorize_script wallet-backup-pull)"
