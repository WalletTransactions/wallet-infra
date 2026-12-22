#!/bin/bash
# Автозапуск спутника при включении ПК: пользовательская служба wallet-satellite.
# Нужен linger (loginctl enable-linger), иначе служба ждала бы входа в систему.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
[[ "$(loginctl show-user "$USER" -p Linger --value)" == yes ]] || { echo "ошибка: включите linger: loginctl enable-linger" >&2; exit 1; }
mkdir -p ~/.config/systemd/user
sed "s|@ROOT@|$ROOT|" "$HERE/wallet-satellite.service" > ~/.config/systemd/user/wallet-satellite.service
systemctl --user daemon-reload
systemctl --user enable wallet-satellite.service
systemctl --user restart wallet-satellite.service
systemctl --user status wallet-satellite.service --no-pager -n 3 | head -8
