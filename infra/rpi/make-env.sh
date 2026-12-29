#!/usr/bin/env bash
# Env-файлы сервисов Pi в ~/.config/wallet-secrets/rpi/ (600). Значения не печатаются.
#
#   infra/rpi/make-env.sh           # до переезда: свой бот и свой ключ JWT контура rpi
#   infra/rpi/make-env.sh --prod    # prod: бот и ключ JWT из секретов prod
#
# --prod — только в момент переезда, когда wallet-prod на ПК остановлен: у одного
# токена бота может быть один процесс, иначе Telegram отвечает 409.
#
# Пароли ролей Postgres всегда свои (rpi/db.env). Настройки Google, ADMIN_EMAILS и
# секреты обмена токенов — из секретов prod в обоих режимах.
set -euo pipefail
umask 077

SECRETS_ROOT="${SECRETS_ROOT:-$HOME/.config/wallet-secrets}"
PROD="$SECRETS_ROOT/prod"
OUT="$SECRETS_ROOT/rpi"
PUBLIC_URL="${PUBLIC_URL:-https://rpi1.tail5afb65.ts.net:8443}"

mode=stage
case "${1:-}" in
    "") ;;
    --prod) mode=prod ;;
    *) echo "usage: make-env.sh [--prod]" >&2; exit 2 ;;
esac

# get <файл> <ключ> — последнее значение, как у env_file в compose; нет — ошибка.
get() {
    local v
    v="$(sed -n "s/^$2=//p" "$1" | tail -n1)"
    [[ -n "$v" ]] || { echo "в $1 нет $2" >&2; return 1; }
    printf '%s' "$v"
}
get_or() { local v; v="$(sed -n "s/^$2=//p" "$1" | tail -n1)"; printf '%s' "${v:-$3}"; }

# write <сервис> — env из stdin; подменяется целиком, только если собран без ошибок.
write() {
    { echo "# создаёт infra/rpi/make-env.sh ($mode), не править руками"; cat; } > "$OUT/$1.env.new"
    chmod 600 "$OUT/$1.env.new"
    mv "$OUT/$1.env.new" "$OUT/$1.env"
    echo "$1.env: $(grep -c '=' "$OUT/$1.env") переменных"
}

DB="$OUT/db.env"
url() { # url <префикс ключей>
    local user pass name
    user="$(get "$DB" "$1_POSTGRES_USER")"; pass="$(get "$DB" "$1_POSTGRES_PASSWORD")"
    name="$(get "$DB" "$1_POSTGRES_DB")"
    printf 'postgresql://%s:%s@127.0.0.1:5432/%s' "$user" "$pass" "$name"
}

if [[ "$mode" == prod ]]; then
    TG="$PROD/wallet-telegram.env"
    BOT_SECRET="$(get "$TG" TELEGRAM_SERVICE_SECRET)"
    # У google-auth вместо секрета может стоять его хеш (infra/env/hash-service-secrets.sh).
    BOT_SECRET_AUTH="$(get "$PROD/google-auth.env" TELEGRAM_SERVICE_SECRET)"
    JWT_KEY="$PROD/jwt_signing_key.pem"
else
    TG="$OUT/telegram.env"
    [[ -s "$OUT/telegram-service-secret" ]] || openssl rand -hex 24 > "$OUT/telegram-service-secret"
    BOT_SECRET="$(cat "$OUT/telegram-service-secret")"
    BOT_SECRET_AUTH="$BOT_SECRET"
    JWT_KEY="$OUT/jwt_signing_key.pem"
fi
[[ -s "$JWT_KEY" ]] || { echo "нет ключа $JWT_KEY" >&2; exit 1; }

# Все значения читаются ДО записи: в подстановке внутри heredoc ошибка get потерялась бы.
G="$PROD/google-auth.env"
google_id="$(get "$G" GOOGLE_CLIENT_ID)"
google_secret="$(get "$G" GOOGLE_CLIENT_SECRET)"
admin_emails="$(get "$G" ADMIN_EMAILS)"
exchange="$(get "$G" TOKEN_EXCHANGE_SECRETS)"
registration="$(get_or "$G" REGISTRATION open)"
mcp_secret="$(get "$PROD/wallet-mcp.env" AUTH_EXCHANGE_SECRET)"
purge="$(get_or "$PROD/wallet-api.env" SYNC_TOMBSTONE_PURGE off)"
bot_token="$(get "$TG" TELEGRAM_BOT_TOKEN)"
bot_name="$(get "$TG" TELEGRAM_BOT_USERNAME)"
bot_users="$(get "$TG" TELEGRAM_ALLOWED_USER_IDS)"
bot_tz="$(get "$TG" TELEGRAM_DEFAULT_TZ)"
auth_url="$(url AUTH)"; wallet_url="$(url WALLET)"; tg_url="$(url TELEGRAM)"
reader_pass="$(get "$DB" READER_POSTGRES_PASSWORD)"
wallet_db="$(get "$DB" WALLET_POSTGRES_DB)"

# Пароль Redis на Pi (wallet-infra#146, п.1): без него любой локальный процесс
# пишет чужие refresh_token → захват аккаунта. Источник — $OUT/redis-password,
# его создаёт infra/rpi/setup-redis.sh (там же ставит requirepass в Redis), а
# make-env только подхватывает. Нет файла (не настроено) — строки нет, поведение
# прежнее (без AUTH). Пользователь — default (requirepass), поэтому только
# REDIS_PASSWORD, без REDIS_USERNAME (см. google-auth redis_client: пустой
# username → `AUTH <пароль>`).
redis_pw="$(cat "$OUT/redis-password" 2>/dev/null || true)"
redis_auth_line=""
[[ -n "$redis_pw" ]] && redis_auth_line="REDIS_PASSWORD=$redis_pw"

# /internal/* — только на отдельном порту 8081: наружу его выставляет nginx и лишь для ПК.
write google-auth <<ENV
HOST=127.0.0.1
PORT=8080
INTERNAL_HOST=127.0.0.1
INTERNAL_PORT=8081
INTERNAL_ON_PUBLIC_PORT=false
LOG_LEVEL=info
DATABASE_URL=$auth_url
DATABASE_POOL_SIZE=2
REDIS_HOST=127.0.0.1
REDIS_PORT=6379
REDIS_POOL_SIZE=2
$redis_auth_line
JWT_RSA_PRIVATE_KEY_PATH=/etc/wallet/jwt_signing_key.pem
GOOGLE_CLIENT_ID=$google_id
GOOGLE_CLIENT_SECRET=$google_secret
REDIRECT_URL=$PUBLIC_URL/auth/google/callback
ALLOWED_REDIRECT_URIS=$PUBLIC_URL/auth/google/callback
COOKIE_SECURE=true
REGISTRATION=$registration
ADMIN_EMAILS=$admin_emails
TOKEN_EXCHANGE_SECRETS=$exchange
TELEGRAM_BOT_USERNAME=$bot_name
TELEGRAM_SERVICE_SECRET=$BOT_SECRET_AUTH
ENV

write wallet-api <<ENV
HOST=127.0.0.1
PORT=8082
LOG_LEVEL=info
AUTH_SERVICE_URL=http://127.0.0.1:8080
DATABASE_URL=$wallet_url
DATABASE_POOL_SIZE=2
LEDGER_ICON_UPLOAD=on
SYNC_TOMBSTONE_PURGE=$purge
ENV

# Та же база, что у wallet-api, ролью wallet_reader (только чтение).
write wallet-report <<ENV
HOST=127.0.0.1
PORT=8084
LOG_LEVEL=info
AUTH_SERVICE_URL=http://127.0.0.1:8080
REPORTS_DATABASE_URL=postgresql://wallet_reader:$reader_pass@127.0.0.1:5432/$wallet_db
REPORTS_DB_POOL_SIZE=1
REPORT_CACHE_MAX_BYTES=16777216
MALLOC_ARENA_MAX=2
ENV

# 8087 и 8089 слушает nginx (pc-proxy): wallet-ai и wallet-docs живут на ПК.
# Тяжёлый отчёт на Pi 1 идёт дольше 30 с (wallet-api#71).
write wallet-gateway <<ENV
HOST=127.0.0.1
PORT=8090
LOG_LEVEL=info
AUTH_SERVICE_URL=http://127.0.0.1:8080
WALLET_API_URL=http://127.0.0.1:8082
WALLET_WEB_URL=http://127.0.0.1:8083
WALLET_REPORT_API_URL=http://127.0.0.1:8094
WALLET_AI_URL=http://127.0.0.1:8087
WALLET_MCP_URL=http://127.0.0.1:8088
WALLET_DOCS_URL=http://127.0.0.1:8089
WALLET_TELEGRAM_URL=http://127.0.0.1:8086
WALLET_READ_TIMEOUT_SEC=60
WALLET_REPORT_READ_TIMEOUT_SEC=300
TRUST_FORWARDED_HEADERS=true
ENV

write wallet-mcp <<ENV
HOST=127.0.0.1
PORT=8088
LOG_LEVEL=info
AUTH_SERVICE_URL=http://127.0.0.1:8080
AUTH_INTERNAL_URL=http://127.0.0.1:8081
AUTH_EXCHANGE_SECRET=$mcp_secret
WALLET_REPORT_URL=http://127.0.0.1:8094
WALLET_DOCS_URL=http://127.0.0.1:8089
MALLOC_ARENA_MAX=2
ENV

write wallet-telegram <<ENV
HOST=127.0.0.1
PORT=8086
LOG_LEVEL=info
TELEGRAM_BOT_TOKEN=$bot_token
TELEGRAM_BOT_USERNAME=$bot_name
TELEGRAM_ALLOWED_USER_IDS=$bot_users
TELEGRAM_DEFAULT_TZ=$bot_tz
TELEGRAM_SERVICE_SECRET=$BOT_SECRET
AUTH_SERVICE_URL=http://127.0.0.1:8080
AUTH_INTERNAL_URL=http://127.0.0.1:8081
WALLET_API_URL=http://127.0.0.1:8082
WALLET_REPORT_URL=http://127.0.0.1:8094
WALLET_AI_URL=http://127.0.0.1:8087
DATABASE_URL=$tg_url
ENV

# Какой ключ ставить, install.sh узнаёт отсюда: rpi/jwt_signing_key.pem не перезаписываем.
printf '%s\n' "$JWT_KEY" > "$OUT/jwt_key_path"
echo "режим: $mode"
