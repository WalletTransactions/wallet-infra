#!/usr/bin/env bash
# Откат сервиса контура rpi на предыдущий бинарь (его сохранил install.sh как <бинарь>.prev).
#
#   infra/rpi/rollback.sh <google-auth|wallet-api|wallet-gateway|wallet-report|wallet-telegram>
#
# Меняет бинарь и .prev местами (повторный запуск откатывает «обратно»), перезапускает
# сервис и показывает, что он поднялся. Конфиг (/etc/wallet) и схему БД не трогает:
# миграции в проекте идут по expand/contract, так что предыдущий бинарь со схемой
# нового совместим; если нет — это решается отдельно, не откатом бинаря.
set -euo pipefail

SVC="${1:?usage: rollback.sh <сервис>}"
PI="${PI:-ivan@rpi1.tail5afb65.ts.net}"
PI_KEY="${PI_KEY:-$HOME/.ssh/id_ed25519_rpi1}"

case "$SVC" in
    google-auth)    BIN=google_auth;    UNIT=wallet-google-auth ;;
    wallet-api)     BIN=wallet_api;     UNIT=wallet-api ;;
    wallet-gateway) BIN=wallet_gateway; UNIT=wallet-gateway ;;
    wallet-report)  BIN=wallet_report;  UNIT=wallet-report ;;
    wallet-telegram) BIN=wallet_telegram; UNIT=wallet-telegram ;;
    *) echo "неизвестный сервис: $SVC" >&2; exit 2 ;;
esac

ssh -i "$PI_KEY" -o BatchMode=yes "$PI" "set -e
    B=/opt/wallet/bin/$BIN
    [ -f \$B.prev ] || { echo 'нет \$B.prev — откатываться не на что' >&2; exit 1; }
    sudo mv \$B \$B.swap && sudo mv \$B.prev \$B && sudo mv \$B.swap \$B.prev
    sudo systemctl restart $UNIT.service
    sleep 3
    systemctl is-active $UNIT.service
    echo \"версия после отката: \$(sha256sum \$B | cut -c1-12)  (бывший: \$(sha256sum \$B.prev | cut -c1-12))\"
"
