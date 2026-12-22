#!/usr/bin/env bash
# Выкат статики wallet-web на контур rpi (nginx-light из apt, loopback :8083).
#
#   infra/rpi/install-web.sh <версия>   # из образа ghcr, как в test
#   infra/rpi/install-web.sh            # из рабочей папки wallet-web, для отладки
#
# Из рабочей папки повторяет шаги wallet-web/Containerfile: cache-busting app.js/style.css по md5
# (на ВРЕМЕННОЙ копии, исходники не меняются) и version.json. Переменные: PI, PI_KEY, REPOS.
set -euo pipefail

REPOS="${REPOS:-/run/media/ivan/DATA/Docums/Developments/WalletTransactions}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"
TMP="$(mktemp -d)"
cid=""
trap '[[ -z "$cid" ]] || docker rm "$cid" >/dev/null; rm -rf "$TMP"' EXIT

VERSION="${1:-}"
if [[ -n "$VERSION" ]]; then
    VERSION="${VERSION#v}"
    image="ghcr.io/wallettransactions/wallet-web:$VERSION"
    docker pull -q "$image" >/dev/null || die "нет образа $image"
    cid="$(docker create "$image")"
    docker cp -q "$cid:/usr/share/nginx/html" "$TMP/site"
    docker cp -q "$cid:/etc/nginx/version.json.in" "$TMP/version.json.in"
else
    WEB="$REPOS/wallet-web"
    VERSION="$(head -n1 "$WEB/VERSION" | tr -d '[:space:]')"
    COMMIT="$(git -C "$WEB" describe --tags --always --dirty --abbrev=8)"
    cp -r "$WEB/site" "$TMP/site"
    for f in app.js style.css; do
        v="$(md5sum "$TMP/site/$f" | cut -c1-10)"
        sed -i "s|\"/$f\"|\"/$f?v=$v\"|" "$TMP/site/index.html"
    done
    printf '{"build":"%s-rpi","git_commit":"%s","service":"wallet-web","started_at":"@STARTED_AT@","version":"%s"}\n' \
        "$VERSION" "$COMMIT" "$VERSION" > "$TMP/version.json.in"
fi
grep -q 'app.js?v=' "$TMP/site/index.html" && grep -q 'style.css?v=' "$TMP/site/index.html" || die "в index.html нет меток версий"
# Предел параллельных запросов отчётов (wallet-web 1.2.0, /config.json); на Pi 1 — по одному.
WEB_REPORTS_MAX_CONCURRENCY="${WEB_REPORTS_MAX_CONCURRENCY:-1}"
case "$WEB_REPORTS_MAX_CONCURRENCY" in ''|*[!0-9]*) echo "WEB_REPORTS_MAX_CONCURRENCY: целое >= 0" >&2; exit 2;; esac
printf '{"reports_max_concurrency":%s}\n' "$WEB_REPORTS_MAX_CONCURRENCY" > "$TMP/config.json"
cp "$HERE/nginx/wallet-web.conf" "$HERE/nginx/version-json.sh" "$HERE/systemd/nginx-wallet-web.conf" "$TMP/"
tar -C "$TMP" -cz --owner=0 --group=0 . | pi 'rm -rf ~/stage-web && mkdir ~/stage-web && tar -C ~/stage-web -xz'

pi "set -e; cd ~/stage-web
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
    curl -fs http://127.0.0.1:8083/version.json | tee /dev/stderr | grep -q '\"version\":\"${VERSION%%-rc.*}\"'
    ss -ltn | grep -E ':(80|8083) ' || true
"
