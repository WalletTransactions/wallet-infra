#!/usr/bin/env bash
# Redis на Pi: сессии на карте (AOF) + ПАРОЛЬ (wallet-infra#146, п.1). Без пароля
# любой локальный процесс на Pi пишет refresh_token:<sha> с чужим user_id →
# захват аккаунта. Ставим requirepass (пользователь default; google-auth шлёт
# `AUTH <пароль>` — см. его redis_client, пустой username). Повторный запуск
# безвреден.
#
#   infra/rpi/setup-redis.sh
#
# Пароль создаётся один раз на ПК в $SECRETS_ROOT/rpi/redis-password (0600) и
# тем же значением выставляется requirepass на Pi; infra/rpi/make-env.sh потом
# подхватывает его в google-auth.env (REDIS_PASSWORD). Значение не печатается.
#
# ПОРЯДОК ВЫКАТА (иначе — короткий сбой входа):
#   1) bash infra/rpi/setup-redis.sh          # создаёт пароль, ставит requirepass
#   2) bash infra/rpi/make-env.sh [--prod]    # пишет REDIS_PASSWORD в google-auth.env
#   3) выкатить env и ПЕРЕЗАПУСТИТЬ google-auth (берёт пароль; краткий блип входа)
#   4) проверить вход; `redis-cli ping` без пароля → NOAUTH
# Откат: redis-cli -a <pw> config set requirepass "" ; убрать строку из
#   /etc/redis/redis.conf ; make-env без пароля (удалить redis-password) ; рестарт.
#
# Порядок AOF важен: AOF включается на работающем Redis (он сразу пишет в него все
# ключи) и только потом в конфиге. Перезапуск с appendonly yes без готового AOF
# поднял бы пустую базу.
set -euo pipefail

PI="${PI:-ivan@rpi1.tail5afb65.ts.net}"
PI_KEY="${PI_KEY:-$HOME/.ssh/id_ed25519_rpi1}"
SECRETS_ROOT="${SECRETS_ROOT:-$HOME/.config/wallet-secrets}"

# Пароль Redis — один источник истины на ПК; make-env.sh читает тот же файл.
PWFILE="$SECRETS_ROOT/rpi/redis-password"
mkdir -p "$SECRETS_ROOT/rpi"
chmod 700 "$SECRETS_ROOT/rpi" 2>/dev/null || true
if [[ ! -s "$PWFILE" ]]; then
    ( umask 077; openssl rand -hex 32 > "$PWFILE" )
    echo "создан $PWFILE (пароль Redis, 0600)"
fi
chmod 600 "$PWFILE" 2>/dev/null || true
REDIS_PW="$(cat "$PWFILE")"

# Пароль — первой строкой stdin: в аргументах его видно в ps, а у sudo — и в журнале.
{ printf "REDIS_PW='%s'\n" "$REDIS_PW"; cat <<'REMOTE'
set -euo pipefail
conf=/etc/redis/redis.conf
info() { redis-cli info persistence | tr -d '\r' | sed -n "s/^$1://p"; }

# Идемпотентность: если Redis уже под паролем, аутентифицируем ВСЕ redis-cli
# (redis-cli читает пароль из REDISCLI_AUTH). На первом прогоне пароля ещё нет —
# ping отвечает PONG, REDISCLI_AUTH не ставим.
if redis-cli ping 2>&1 | grep -q NOAUTH; then export REDISCLI_AUTH="$REDIS_PW"; fi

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
sudo grep -q "^requirepass " "$conf" || sudo cp -p "$conf" "$conf.before-auth"
set_conf appendonly yes
set_conf appendfsync everysec
set_conf auto-aof-rewrite-min-size 8mb

# --- Пароль (requirepass) ---
# Включаем на работающем Redis (новые подключения сразу требуют AUTH; текущие
# подключения google-auth из пула доживут до переподключения — рестарт в п.3
# выката), затем сохраняем в конфиг, чтобы пережило перезагрузку.
cur="$(redis-cli config get requirepass | tail -n1 || true)"
if [[ "$cur" != "$REDIS_PW" ]]; then
    printf 'config set requirepass %s\n' "$REDIS_PW" | redis-cli >/dev/null
    export REDISCLI_AUTH="$REDIS_PW"
fi
sudo sed -i "/^requirepass /d" "$conf"
echo "requirepass $REDIS_PW" | sudo tee -a "$conf" >/dev/null

echo "AOF включён, ключей: $(redis-cli dbsize)"
echo "requirepass: активен (redis-cli ping под AUTH → $(redis-cli ping))"
if ( unset REDISCLI_AUTH; redis-cli ping 2>&1 | grep -q NOAUTH ); then
    echo "без пароля: NOAUTH — незапароленный доступ закрыт"
else
    echo "ВНИМАНИЕ: без пароля Redis всё ещё отвечает — проверь requirepass вручную" >&2
fi
sudo ls -la /var/lib/redis/appendonlydir
REMOTE
} | ssh -i "$PI_KEY" -o BatchMode=yes "$PI" 'bash -s'
