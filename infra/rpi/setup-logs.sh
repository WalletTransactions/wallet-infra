#!/usr/bin/env bash
# Логи prod с Pi в OpenSearch на ПК: ключ только на чтение журнала сервисов и размер журнала.
# Журнал Pi живёт в памяти (карта не изнашивается) и служит буфером, пока стек логов на ПК
# выключен. Забирает контейнер pi-journal (infra/logging). Повторный запуск безвреден.
#
#   infra/rpi/setup-logs.sh
set -euo pipefail
umask 077
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"
make_pi_key "$SECRETS/logs" pi-logs wallet-logs-pull
pi 'set -euo pipefail
    t=$(mktemp); cat > $t; sudo install -D -m 755 $t /opt/wallet/logs/serve.sh; rm -f $t
    printf "[Journal]\nStorage=volatile\nRuntimeMaxUse=32M\n" | sudo tee /etc/systemd/journald.conf.d/wallet-volatile.conf >/dev/null
    sudo systemctl restart systemd-journald' < "$HERE/logs/serve.sh"
printf 'restrict,command="/opt/wallet/logs/serve.sh" %s\n' "$(cat "$SECRETS/logs/id_ed25519.pub")" \
    | pi "$(authorize_script wallet-logs-pull)"
echo "готово; если стек логов запущен: docker compose -f infra/logging/compose.yaml restart pi-journal"
