#!/usr/bin/env bash
# Выкат статики wallet-web на контур rpi (nginx-light из apt, loopback :8083).
#
#   infra/rpi/install-web.sh
#
# Повторяет шаги wallet-web/Containerfile: cache-busting app.js/style.css по md5
# (на ВРЕМЕННОЙ копии, исходники не меняются) и version.json. Переменные: PI, PI_KEY, REPOS.
set -euo pipefail

PI="${PI:-ivan@rpi1.tail5afb65.ts.net}"
PI_KEY="${PI_KEY:-$HOME/.ssh/id_ed25519_rpi1}"
REPOS="${REPOS:-/run/media/ivan/DATA/Docums/Developments/WalletTransactions}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SSH=(ssh -i "$PI_KEY" -o BatchMode=yes "$PI")

WEB="$REPOS/wallet-web"
VERSION="$(head -n1 "$WEB/VERSION" | tr -d '[:space:]')"
COMMIT="$(git -C "$WEB" describe --tags --always --dirty --abbrev=8)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cp -r "$WEB/site" "$TMP/site"
for f in app.js style.css; do
    v="$(md5sum "$TMP/site/$f" | cut -c1-10)"
    sed -i "s|\"/$f\"|\"/$f?v=$v\"|" "$TMP/site/index.html"
done
grep -q 'app.js?v=' "$TMP/site/index.html" && grep -q 'style.css?v=' "$TMP/site/index.html"
# Предел параллельных запросов отчётов (wallet-web 1.2.0, /config.json); на Pi 1 — по одному.
WEB_REPORTS_MAX_CONCURRENCY="${WEB_REPORTS_MAX_CONCURRENCY:-1}"
case "$WEB_REPORTS_MAX_CONCURRENCY" in ''|*[!0-9]*) echo "WEB_REPORTS_MAX_CONCURRENCY: целое >= 0" >&2; exit 2;; esac
printf '{"reports_max_concurrency":%s}\n' "$WEB_REPORTS_MAX_CONCURRENCY" > "$TMP/config.json"
printf '{"build":"%s-rpi","git_commit":"%s","service":"wallet-web","started_at":"@STARTED_AT@","version":"%s"}\n' \
    "$VERSION" "$COMMIT" "$VERSION" > "$TMP/version.json.in"

"${SSH[@]}" "rm -rf ~/stage-web && mkdir -p ~/stage-web"
scp -q -i "$PI_KEY" -r "$TMP/site" "$TMP/version.json.in" "$TMP/config.json" \
    "$HERE/nginx/wallet-web.conf" "$HERE/nginx/version-json.sh" \
    "$HERE/systemd/nginx-wallet-web.conf" "$PI:~/stage-web/"

"${SSH[@]}" "set -e; cd ~/stage-web
    # пакет не должен успеть открыть стандартную страницу на :80 до нашей настройки
    printf '#!/bin/sh\nexit 101\n' | sudo tee /usr/sbin/policy-rc.d >/dev/null; sudo chmod +x /usr/sbin/policy-rc.d
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends nginx-light >/dev/null
    sudo rm -f /usr/sbin/policy-rc.d
    sudo install -d -m 755 /opt/wallet/wallet-web /etc/systemd/system/nginx.service.d
    sudo rm -rf /opt/wallet/wallet-web/site
    sudo cp -r site /opt/wallet/wallet-web/site
    sudo chmod -R a+rX /opt/wallet/wallet-web
    sudo install -m 644 version.json.in /opt/wallet/wallet-web/version.json.in
    sudo install -m 644 config.json /opt/wallet/wallet-web/config.json
    sudo install -m 755 version-json.sh /opt/wallet/wallet-web/version-json.sh
    sudo install -m 644 wallet-web.conf /etc/nginx/nginx.conf
    sudo install -m 644 nginx-wallet-web.conf /etc/systemd/system/nginx.service.d/wallet-web.conf
    sudo nginx -t
    sudo systemctl daemon-reload
    sudo systemctl enable nginx.service >/dev/null 2>&1
    sudo systemctl restart nginx.service
    cd ~ && rm -rf ~/stage-web
    sleep 2
    systemctl is-active nginx.service
    curl -s -o /dev/null -w 'GET / -> %{http_code}\n' http://127.0.0.1:8083/
    curl -s http://127.0.0.1:8083/version.json; echo
    ss -ltn | grep -E ':(80|8083) ' || true
"
