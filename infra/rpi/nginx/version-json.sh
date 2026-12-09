#!/bin/sh
# Время запуска nginx в /version и /version.json (аналог wallet-web/entrypoint/
# 40-version-json.sh из образа). Вызывается drop-in'ом nginx.service (ExecStartPre)
# на каждом старте и перезапуске, шаблон — version.json.in рядом.
set -eu
started_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
sed "s/@STARTED_AT@/${started_at}/" /opt/wallet/wallet-web/version.json.in > /opt/wallet/wallet-web/version.json
