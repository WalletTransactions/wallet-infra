#!/usr/bin/env bash
# Выкат сервиса контура rpi (Raspberry Pi 1 B, без Docker) с ПК на Pi.
#
#   infra/rpi/install.sh <google-auth|wallet-api|wallet-gateway|wallet-report|wallet-telegram>
#   (статику wallet-web и nginx ставит отдельный install-web.sh)
#
# Берёт собранный под ARMv6 бинарь (BIN_DIR/<сервис>/<бинарь>, его делает
# сборка в контейнере под qemu — см. README.md), статику сервиса из его
# репозитория (openapi.yaml, third_party/swagger-ui), env из
# ~/.config/wallet-secrets/rpi/<сервис>.env и systemd-юнит из infra/rpi/systemd/.
# Секреты по пути только копируются, нигде не печатаются.
#
# Переменные: PI (по умолчанию ivan@rpi1.tail5afb65.ts.net), PI_KEY, BIN_DIR, REPOS.
set -euo pipefail

SVC="${1:?usage: install.sh <google-auth|wallet-api|wallet-gateway|wallet-report|wallet-telegram>}"
PI="${PI:-ivan@rpi1.tail5afb65.ts.net}"
PI_KEY="${PI_KEY:-$HOME/.ssh/id_ed25519_rpi1}"
SECRETS="${SECRETS:-$HOME/.config/wallet-secrets/rpi}"
REPOS="${REPOS:-/run/media/ivan/DATA/Docums/Developments/WalletTransactions}"
BIN_DIR="${BIN_DIR:-/run/media/ivan/DATA/Docums/Developments/projects/2026-12-09_rpi-contour-rollout/build/out}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

case "$SVC" in
    google-auth) BIN=google_auth; UNIT=wallet-google-auth; USR=wallet-auth ;;
    wallet-api)  BIN=wallet_api;  UNIT=wallet-api;         USR=wallet-api ;;
    wallet-gateway) BIN=wallet_gateway; UNIT=wallet-gateway; USR=wallet-gateway ;;
    wallet-report)  BIN=wallet_report;  UNIT=wallet-report;  USR=wallet-report ;;
    wallet-telegram) BIN=wallet_telegram; UNIT=wallet-telegram; USR=wallet-telegram ;;
    *) echo "неизвестный сервис: $SVC" >&2; exit 2 ;;
esac

SSH=(ssh -i "$PI_KEY" -o BatchMode=yes "$PI")
STAGE="stage-$SVC"

# 1. всё нужное — в каталог на Pi (без прав root)
"${SSH[@]}" "rm -rf ~/$STAGE && mkdir -p ~/$STAGE"
scp -q -i "$PI_KEY" -r \
    "$BIN_DIR/$SVC/$BIN" \
    "$REPOS/$SVC/openapi.yaml" \
    "$REPOS/$SVC/third_party/swagger-ui" \
    "$SECRETS/$SVC.env" \
    "$HERE/systemd/$UNIT.service" \
    "$PI:~/$STAGE/"
if [ "$SVC" = "google-auth" ]; then
    scp -q -i "$PI_KEY" "$SECRETS/jwt_signing_key.pem" "$PI:~/$STAGE/"
fi

# 2. раскладка по местам под sudo
"${SSH[@]}" "set -e; cd ~/$STAGE
    id $USR >/dev/null 2>&1 || sudo useradd --system --no-create-home --shell /usr/sbin/nologin $USR
    sudo install -d -m 755 /opt/wallet/bin /opt/wallet/$SVC/vendor /etc/wallet
    # предыдущий бинарь — для отката (infra/rpi/rollback.sh)
    if [ -f /opt/wallet/bin/$BIN ]; then sudo cp -p /opt/wallet/bin/$BIN /opt/wallet/bin/$BIN.prev; fi
    sudo install -m 755 $BIN /opt/wallet/bin/$BIN
    sudo install -m 644 openapi.yaml /opt/wallet/$SVC/openapi.yaml
    sudo rm -rf /opt/wallet/$SVC/vendor/swagger-ui
    sudo cp -r swagger-ui /opt/wallet/$SVC/vendor/swagger-ui
    sudo chmod -R a+rX /opt/wallet/$SVC
    sudo install -m 600 -o root -g root $SVC.env /etc/wallet/$SVC.env
    if [ -f jwt_signing_key.pem ]; then sudo install -m 600 -o $USR -g $USR jwt_signing_key.pem /etc/wallet/jwt_signing_key.pem; fi
    sudo install -m 644 $UNIT.service /etc/systemd/system/$UNIT.service
    sudo systemctl enable systemd-time-wait-sync.service >/dev/null 2>&1 || true
    sudo systemctl daemon-reload
    sudo systemctl enable $UNIT.service >/dev/null 2>&1
    sudo systemctl restart $UNIT.service
    cd ~ && rm -rf ~/$STAGE
    sleep 3
    systemctl is-active $UNIT.service
    systemctl show $UNIT.service -p MainPID -p MemoryCurrent
"
