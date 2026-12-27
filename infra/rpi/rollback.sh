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
pi_do rollback "$SVC"
