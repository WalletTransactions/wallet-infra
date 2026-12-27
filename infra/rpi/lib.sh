# Общее для скриптов infra/rpi: подключение к Pi и таблица сервисов. Подключается через source.
PI="${PI:-ivan@rpi1.tail5afb65.ts.net}"
PI_KEY="${PI_KEY:-$HOME/.ssh/id_ed25519_rpi1}"
SECRETS="${SECRETS:-$HOME/.config/wallet-secrets/rpi}"
SERVICES="google-auth wallet-api wallet-report wallet-mcp wallet-gateway wallet-telegram"

die() { echo "ошибка: $*" >&2; exit 1; }

# Личного ключа нет (контейнер Jenkins) — ключ выката из setup-deploy-key.sh.
if [[ ! -f "$PI_KEY" && -f "$SECRETS/deploy/ssh_config" ]]; then
    pi() { ssh -F "$SECRETS/deploy/ssh_config" pi-deploy "$@"; }
    pi_do() { pi "$*"; }   # ключ выката сам запускает wallet-deploy (forced command)
else
    pi() { ssh -i "$PI_KEY" -o BatchMode=yes -o ConnectTimeout=20 "$PI" "$@"; }
    pi_do() { pi "sudo /usr/local/sbin/wallet-deploy --ssh '$*'"; }
fi
# pi_do <команда wallet-deploy> — выкат и всё, что запускает Jenkins, ходит только так.
# pi <shell> — личный ключ владельца, для setup-*.sh и восстановления.

# make_pi_key <каталог> <Host> <комментарий> — отдельный ключ к Pi и ssh_config к нему.
# HostName — адрес, а не имя: контейнер Jenkins не знает имён tailnet.
make_pi_key() {
    local host="${PI#*@}"
    mkdir -p "$1"
    [[ -f "$1/id_ed25519" ]] || ssh-keygen -q -t ed25519 -N '' -C "$3" -f "$1/id_ed25519"
    ssh-keygen -F "$host" | grep -v '^#' > "$1/known_hosts" || die "ключа $host нет в known_hosts"
    cat > "$1/ssh_config" <<CONF
Host $2
    HostName $(pi tailscale ip -4)
    HostKeyAlias $host
    User ${PI%@*}
    IdentityFile $1/id_ed25519
    IdentitiesOnly yes
    UserKnownHostsFile $1/known_hosts
    StrictHostKeyChecking yes
    BatchMode yes
    ConnectTimeout 20
CONF
}

# authorize_script <комментарий> — команда для Pi: строка ключа из stdin заменяет
# прежнюю строку с тем же комментарием, остальные ключи не трогаются.
authorize_script() {
    echo "set -euo pipefail; umask 077; f=~/.ssh/authorized_keys
        { grep -v ' $1\$' \$f || true; cat; } > \$f.new; mv \$f.new \$f"
}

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
