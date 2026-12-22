#!/usr/bin/env bash
# Откат сервиса контура rpi на предыдущий бинарь (его сохранил install.sh как <бинарь>.prev).
#
#   infra/rpi/rollback.sh <сервис>
#
# Меняет бинарь и .prev местами (повторный запуск откатывает «обратно»), перезапускает
# сервис и показывает, что он поднялся. Конфиг (/etc/wallet) и схему БД не трогает:
# миграции в проекте идут по expand/contract, так что предыдущий бинарь со схемой
# нового совместим; если нет — это решается отдельно, не откатом бинаря.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"
SVC="${1:?usage: rollback.sh <сервис>}"
service_vars "$SVC"

pi "set -e
    B=/opt/wallet/bin/$BIN
    [ -f \$B.prev ] || { echo 'нет \$B.prev — откатываться не на что' >&2; exit 1; }
    sudo mv \$B \$B.swap && sudo mv \$B.prev \$B && sudo mv \$B.swap \$B.prev
    sudo systemctl restart $UNIT.service
    sleep 3
    systemctl is-active $UNIT.service
    echo \"версия после отката: \$(sha256sum \$B | cut -c1-12)  (бывший: \$(sha256sum \$B.prev | cut -c1-12))\"
"
