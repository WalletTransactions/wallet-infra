# Общее для скриптов infra/rpi: подключение к Pi и таблица сервисов. Подключается через source.
PI="${PI:-ivan@rpi1.tail5afb65.ts.net}"
PI_KEY="${PI_KEY:-$HOME/.ssh/id_ed25519_rpi1}"
SECRETS="${SECRETS:-$HOME/.config/wallet-secrets/rpi}"
SERVICES="google-auth wallet-api wallet-report wallet-mcp wallet-gateway wallet-telegram"

die() { echo "ошибка: $*" >&2; exit 1; }
pi() { ssh -i "$PI_KEY" -o BatchMode=yes -o ConnectTimeout=20 "$PI" "$@"; }

# service_vars <сервис> — BIN, UNIT, USR, PORT; у сервисов со своей базой ещё
# MIG_DIR (каталог миграций на Pi) и DB_KEY (префикс ключей в db.env).
service_vars() {
    BIN="${1//-/_}"; UNIT="$1"; USR="$1"; MIG_DIR=""; DB_KEY=""
    case "$1" in
        google-auth)     UNIT=wallet-google-auth; USR=wallet-auth; PORT=8080; MIG_DIR=auth; DB_KEY=AUTH ;;
        wallet-api)      PORT=8082; MIG_DIR=wallet; DB_KEY=WALLET ;;
        wallet-report)   PORT=8084 ;;
        wallet-telegram) PORT=8086; MIG_DIR=telegram; DB_KEY=TELEGRAM ;;
        wallet-mcp)      PORT=8088 ;;
        wallet-gateway)  PORT=8090 ;;
        *) die "неизвестный сервис: $1 (есть: $SERVICES)" ;;
    esac
}

db_value() { sed -n "s/^$1=//p" "$SECRETS/db.env" | tail -n1; }
