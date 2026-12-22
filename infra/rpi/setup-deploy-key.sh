#!/usr/bin/env bash
# Ключ, которым Jenkins выкатывает prod на Pi: ~/.config/wallet-secrets/rpi/deploy.
# Это полный доступ пользователя ivan (выкату нужен sudo), но только с адреса ПК в
# Tailscale и без проброса портов. Отозвать — удалить строку wallet-deploy из
# ~/.ssh/authorized_keys на Pi. Повторный запуск ключ не меняет.
#
#   infra/rpi/setup-deploy-key.sh
set -euo pipefail
umask 077
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
make_pi_key "$SECRETS/deploy" pi-deploy wallet-deploy
printf 'restrict,from="%s" %s\n' "$(tailscale ip -4)" "$(cat "$SECRETS/deploy/id_ed25519.pub")" \
    | pi "$(authorize_script wallet-deploy)"
ssh -F "$SECRETS/deploy/ssh_config" pi-deploy 'echo "ключ работает: $(hostname), sudo: $(sudo -n id -un)"' </dev/null
