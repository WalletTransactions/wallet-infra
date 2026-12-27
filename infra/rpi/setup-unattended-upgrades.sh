#!/usr/bin/env bash
# Автоустановка security-патчей Debian на Pi (wallet-infra#146, п.5): без
# unattended-upgrades обновления безопасности не ставятся сами, и свежесть
# nginx/openssh/redis со временем деградирует. На Pi 1 стоит Raspbian: отдельного
# security-источника у него нет, исправления приходят в общий trixie, поэтому
# разрешён весь origin Raspbian и Raspberry Pi Foundation (оттуда идут openssl и
# libc). Ядро, прошивка, NetworkManager и tailscale сами не обновляются. С авто-очисткой, без
# авто-ребута (Pi — prod; перезагрузку планирует владелец). Идемпотентно.
#
#   infra/rpi/setup-unattended-upgrades.sh
set -euo pipefail

PI="${PI:-ivan@rpi1.tail5afb65.ts.net}"
PI_KEY="${PI_KEY:-$HOME/.ssh/id_ed25519_rpi1}"

ssh -i "$PI_KEY" -o BatchMode=yes "$PI" 'bash -s' <<'REMOTE'
set -euo pipefail

sudo DEBIAN_FRONTEND=noninteractive apt-get update -qq
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq unattended-upgrades apt-listchanges

sudo tee /etc/apt/apt.conf.d/50unattended-upgrades-wallet >/dev/null <<'CONF'
Unattended-Upgrade::Origins-Pattern {
    "origin=Raspbian,codename=${distro_codename},label=Raspbian";
    "origin=Raspberry Pi Foundation,codename=${distro_codename}";
};
// Начала имён: то, после чего Pi может не загрузиться или потерять сеть, — вручную.
Unattended-Upgrade::Package-Blacklist {
    "linux-";
    "raspi-firmware";
    "raspberrypi-";
    "rpi-eeprom";
    "firmware-";
    "network-manager";
    "libnm0";
};
// Чистим старые зависимости и загруженные пакеты — карта Pi невелика.
Unattended-Upgrade::Remove-Unused-Kernel-Packages "true";
Unattended-Upgrade::Remove-Unused-Dependencies "true";
Unattended-Upgrade::AutocleanInterval "7";
// prod: НЕ перезагружаемся сами. Если патч требует ребута — только отметка в
// /var/run/reboot-required, перезагрузку планирует владелец.
Unattended-Upgrade::Automatic-Reboot "false";
// Писать лог для разбора.
Unattended-Upgrade::SyslogEnable "true";
CONF

# Фильтр, который не совпал ни с одним источником, молча не обновляет ничего.
for o in Raspbian 'Raspberry Pi Foundation'; do
    apt-cache policy | grep "o=$o,.*n=trixie" >/dev/null \
        || { echo "источника $o на Pi нет — фильтр обновлений не сработает" >&2; exit 1; }
done

# Включить периодический запуск apt (update + unattended-upgrade).
sudo tee /etc/apt/apt.conf.d/20auto-upgrades-wallet >/dev/null <<'CONF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
CONF

sudo systemctl enable --now unattended-upgrades.service >/dev/null 2>&1 || true
echo "=== dry-run (ничего не ставит, показывает что встало бы) ==="
sudo unattended-upgrade --dry-run --debug 2>&1 | grep -iE "Checking|Allowed origins|Packages that will be upgraded|No packages" | head -20 || true
echo "=== таймеры apt ==="
systemctl list-timers 'apt-daily*' --no-pager 2>/dev/null | head -5
echo "unattended-upgrades установлен и включён (авто-ребут выключен)."
REMOTE
