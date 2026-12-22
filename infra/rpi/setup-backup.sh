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

KEYS="$SECRETS/backup"; mkdir -p "$KEYS"
[[ -f "$KEYS/id_ed25519" ]] || ssh-keygen -q -t ed25519 -N '' -C wallet-backup-pull -f "$KEYS/id_ed25519"
PI_HOST="${PI#*@}"
ssh-keygen -F "$PI_HOST" | grep -v '^#' > "$KEYS/known_hosts" || die "ключа $PI_HOST нет в known_hosts"
# Адрес, а не имя: контейнер Jenkins не знает имён tailnet.
cat > "$KEYS/ssh_config" <<CONF
Host pi-backup
    HostName $(pi tailscale ip -4)
    HostKeyAlias $PI_HOST
    User ${PI%@*}
    IdentityFile $KEYS/id_ed25519
    IdentitiesOnly yes
    UserKnownHostsFile $KEYS/known_hosts
    StrictHostKeyChecking yes
    BatchMode yes
    ConnectTimeout 20
CONF
printf 'restrict,command="/opt/wallet/backup/serve.sh" %s\n' "$(cat "$KEYS/id_ed25519.pub")" > "$TMP/pull.pub"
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
    { grep -v " wallet-backup-pull$" ~/.ssh/authorized_keys || true; cat pull.pub; } > ~/.ssh/authorized_keys.new
    chmod 600 ~/.ssh/authorized_keys.new; mv ~/.ssh/authorized_keys.new ~/.ssh/authorized_keys
    sudo install -m 600 -o root -g root backup.env /etc/wallet/backup.env
    sudo install -m 644 wallet-backup.service wallet-backup.timer /etc/systemd/system/
    cd ~; rm -rf ~/stage-backup
    sudo systemctl daemon-reload
    sudo systemctl enable --now wallet-backup.timer
    systemctl list-timers wallet-backup.timer --no-pager | head -2'
