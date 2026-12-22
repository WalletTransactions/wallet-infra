#!/bin/bash
# Автозапуск на ПК: пользовательские службы wallet-satellite (при включении; нужен linger,
# loginctl enable-linger), wallet-report-accel (отчёты prod на ПК) и wallet-lms (LM Studio с моделью, после входа в систему).
#
#   infra/satellite/install-service.sh           # все
#   infra/satellite/install-service.sh --no-lms  # без LM Studio: видеопамять свободна
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
[[ "$(loginctl show-user "$USER" -p Linger --value)" == yes ]] || { echo "ошибка: включите linger: loginctl enable-linger" >&2; exit 1; }
units=(wallet-satellite wallet-report-accel wallet-lms)
if [[ "${1:-}" == --no-lms ]]; then
    units=(wallet-satellite wallet-report-accel)
    systemctl --user disable wallet-lms.service 2>/dev/null || true
fi
mkdir -p ~/.config/systemd/user
for u in "${units[@]}"; do
    sed "s|@ROOT@|$ROOT|; s|@REPOS@|$(dirname "$ROOT")|" "$HERE/$u.service" > ~/.config/systemd/user/"$u.service"
done
systemctl --user daemon-reload
for u in "${units[@]}"; do
    systemctl --user enable "$u.service"
    systemctl --user restart "$u.service"
    systemctl --user status "$u.service" --no-pager -n 3 | head -8
done
