#!/usr/bin/env bash
# Ключ, которым Jenkins выкатывает prod на Pi: ~/.config/wallet-secrets/rpi/deploy.
# Ключ умеет только команды wallet-deploy (install, web, rollback, backup, smoke, dump),
# только с адреса ПК в Tailscale и без проброса портов (#145). Отозвать — удалить строку
# wallet-deploy из ~/.ssh/authorized_keys на Pi. Повторный запуск ключ не меняет, а
# прежнюю строку с полным доступом заменяет.
#
#   infra/rpi/setup-deploy-verbs.sh   # сначала диспетчер
#   infra/rpi/setup-deploy-key.sh
set -euo pipefail
umask 077
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
pi_do ping || die "на Pi нет wallet-deploy — сначала infra/rpi/setup-deploy-verbs.sh"
make_pi_key "$SECRETS/deploy" pi-deploy wallet-deploy
printf 'restrict,from="%s",command="sudo -n /usr/local/sbin/wallet-deploy --ssh \\"$SSH_ORIGINAL_COMMAND\\"" %s\n' \
    "$(tailscale ip -4)" "$(cat "$SECRETS/deploy/id_ed25519.pub")" | pi "$(authorize_script wallet-deploy)"
deploy() { ssh -F "$SECRETS/deploy/ssh_config" pi-deploy "$@" </dev/null; }
deploy ping
! deploy 'sudo id' 2>/dev/null || die "ключ выполняет произвольные команды — проверьте authorized_keys"
echo "ключ ограничен командами wallet-deploy"
