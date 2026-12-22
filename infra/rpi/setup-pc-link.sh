#!/usr/bin/env bash
# Связь Pi и ПК через nginx на Pi: wallet-ai и wallet-docs с ПК и служебный вход
# только для ПК (infra/rpi/nginx/pc-link.conf.in). Нужен nginx из install-web.sh.
#
#   infra/rpi/setup-pc-link.sh
#
# PC_IP — адрес ПК в Tailscale, по умолчанию адрес этой машины.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"
PC_IP="${PC_IP:-$(tailscale ip -4)}"
PI_IP="$(pi tailscale ip -4)"
for ip in "$PC_IP" "$PI_IP"; do [[ "$ip" =~ ^100\.[0-9.]+$ ]] || die "не адрес Tailscale: '$ip'"; done
[[ "$PC_IP" != "$PI_IP" ]] || die "адреса ПК и Pi совпали"

sed -e "s/@PC_IP@/$PC_IP/g" -e "s/@PI_IP@/$PI_IP/g" "$HERE/nginx/pc-link.conf.in" | pi 'sudo tee /etc/nginx/pc-link.new >/dev/null'
pi 'sudo tee /etc/nginx/nginx.new >/dev/null' < "$HERE/nginx/wallet-web.conf"
pi 'sudo bash -s' <<'REMOTE'
set -euo pipefail
# nginx стартует раньше, чем tailscaled получит адрес: разрешить слушать ещё не поднятый.
echo 'net.ipv4.ip_nonlocal_bind = 1' > /etc/sysctl.d/60-wallet-nonlocal-bind.conf
sysctl -q -p /etc/sysctl.d/60-wallet-nonlocal-bind.conf
install -d -m 755 /etc/nginx/wallet.d
cp /etc/nginx/nginx.conf /etc/nginx/nginx.before
[[ ! -f /etc/nginx/wallet.d/pc-link.conf ]] || cp /etc/nginx/wallet.d/pc-link.conf /etc/nginx/pc-link.before
install -m 644 /etc/nginx/nginx.new /etc/nginx/nginx.conf
install -m 644 /etc/nginx/pc-link.new /etc/nginx/wallet.d/pc-link.conf
rm -f /etc/nginx/nginx.new /etc/nginx/pc-link.new
if ! nginx -t; then
    cp /etc/nginx/nginx.before /etc/nginx/nginx.conf
    rm -f /etc/nginx/wallet.d/pc-link.conf
    [[ ! -f /etc/nginx/pc-link.before ]] || cp /etc/nginx/pc-link.before /etc/nginx/wallet.d/pc-link.conf
    echo "конфиг не принят, прежний возвращён" >&2; exit 1
fi
systemctl restart nginx
systemctl is-active nginx
ss -ltn | awk '/:(8083|8087|8089|8094|18080) / { print $4 }'
REMOTE
