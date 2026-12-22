#!/usr/bin/env bash
# Redis на Pi: хранить сессии на карте. google-auth держит в Redis access- и
# refresh-токены, без персистентности перезагрузка Pi разлогинила бы всех
# (спека prod-on-pi, «Сессии переживают перезагрузку»). Повторный запуск безвреден.
#
#   infra/rpi/setup-redis.sh
#
# Порядок важен: AOF включается на работающем Redis (он сразу пишет в него все
# ключи) и только потом в конфиге. Перезапуск с appendonly yes без готового AOF
# поднял бы пустую базу.
set -euo pipefail

PI="${PI:-ivan@rpi1.tail5afb65.ts.net}"
PI_KEY="${PI_KEY:-$HOME/.ssh/id_ed25519_rpi1}"

ssh -i "$PI_KEY" -o BatchMode=yes "$PI" 'bash -s' <<'REMOTE'
set -euo pipefail
conf=/etc/redis/redis.conf
info() { redis-cli info persistence | tr -d '\r' | sed -n "s/^$1://p"; }

# Порог перезаписи 64mb по умолчанию больше maxmemory (32mb): AOF рос бы зря.
redis-cli config set auto-aof-rewrite-min-size 8mb >/dev/null
redis-cli config set appendfsync everysec >/dev/null
redis-cli config set appendonly yes >/dev/null
for _ in $(seq 60); do
    [[ "$(info aof_rewrite_in_progress)" == 0 && "$(info aof_rewrite_scheduled)" == 0 ]] && break
    sleep 1
done
[[ "$(info aof_enabled)" == 1 && "$(info aof_rewrite_in_progress)" == 0 \
    && "$(info aof_last_bgrewrite_status)" == ok ]] \
    || { echo "AOF не готов, конфиг не изменён" >&2; exit 1; }

set_conf() {
    if sudo grep -qE "^$1 " "$conf"; then
        sudo sed -i -E "s|^$1 .*|$1 $2|" "$conf"
    else
        echo "$1 $2" | sudo tee -a "$conf" >/dev/null
    fi
}
sudo cp -n "$conf" "$conf.before-aof"
set_conf appendonly yes
set_conf appendfsync everysec
set_conf auto-aof-rewrite-min-size 8mb
echo "AOF включён, ключей: $(redis-cli dbsize)"
sudo ls -la /var/lib/redis/appendonlydir
REMOTE
