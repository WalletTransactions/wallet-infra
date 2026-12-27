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
tar -C "$TMP" -cz --owner=0 --group=0 . | pi_do web "$VERSION"
