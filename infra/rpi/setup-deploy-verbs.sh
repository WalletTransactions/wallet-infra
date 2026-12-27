#!/usr/bin/env bash
# Ставит на Pi диспетчер выката wallet-deploy и проверенные юниты и конфиги (#145).
# Запускает владелец СВОИМ ключом: у ключа выката на это прав нет — в этом и смысл.
# Повторять после изменений в infra/rpi/{deploy,systemd,nginx}; выкат об этом скажет сам.
#
#   infra/rpi/setup-deploy-verbs.sh
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"
[[ -f "$PI_KEY" ]] || die "нужен личный ключ $PI_KEY"

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/units" "$tmp/nginx"
cp "$HERE/deploy/wallet-deploy" "$tmp/"
cp "$HERE"/systemd/wallet-*.service "$tmp/units/"
cp "$HERE/nginx/wallet-web.conf" "$HERE/nginx/version-json.sh" "$HERE/systemd/nginx-wallet-web.conf" "$tmp/nginx/"
tar -C "$tmp" -cz --owner=0 --group=0 . | pi 'rm -rf ~/stage-verbs && mkdir -m 700 ~/stage-verbs && tar -C ~/stage-verbs -xz'
pi 'sudo bash -s -- "$HOME/stage-verbs"' <<'REMOTE'
set -euo pipefail
cd "$1"
if ! command -v nginx >/dev/null; then
    # пакет не должен успеть открыть стандартную страницу на :80 до нашей настройки
    printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d; chmod +x /usr/sbin/policy-rc.d
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends nginx-light >/dev/null
    rm -f /usr/sbin/policy-rc.d
fi
lib=/usr/local/lib/wallet-deploy
rm -rf "$lib.new"
install -d -m 755 "$lib.new" "$lib.new/units" "$lib.new/nginx"
install -m 644 units/* "$lib.new/units/"
install -m 644 nginx/* "$lib.new/nginx/"
rm -rf "$lib"; mv "$lib.new" "$lib"
install -m 755 -o root -g root wallet-deploy /usr/local/sbin/wallet-deploy
rm -rf "$1"
REMOTE
pi_do ping
