#!/usr/bin/env bash
# Установка сервиса prod на Raspberry Pi 1 B (без Docker) из артефакта ARMv6.
#
#   infra/rpi/install.sh <сервис> <версия>      # 1.2.3 или 1.2.3-rc.1
#   infra/rpi/install.sh <сервис> --from <каталог>   # распакованный артефакт (отладка)
#
# Артефакт ghcr.io/wallettransactions/<сервис>-armv6 собирает CI сервиса
# (.github/workflows/service-armv6.yml): бинарник, openapi.yaml, vendor/swagger-ui,
# migrations. Env — ~/.config/wallet-secrets/rpi/<сервис>.env (make-env.sh), юнит —
# infra/rpi/systemd. Порядок: миграции → бинарник → перезапуск → /healthz и /version.
# Не поднялся — возвращается прежний бинарник, код выхода 1. Дамп перед миграциями
# делает вызывающий (deploy.sh), здесь его нет. Секреты нигде не печатаются.
# Статику wallet-web и nginx ставит install-web.sh.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"

SVC="${1:-}"; [[ -n "$SVC" && -n "${2:-}" ]] || die "usage: install.sh <сервис> <версия> | <сервис> --from <каталог>"
service_vars "$SVC"
# --no-migrate — откат на прежнюю версию: миграции не откатываются и не накатываются.
[[ "${*: -1}" != --no-migrate ]] || MIG_DIR=""
TMP="$(mktemp -d)"
cid=""
cleanup() { [[ -z "$cid" ]] || docker rm "$cid" >/dev/null; rm -rf "$TMP"; }
trap cleanup EXIT

expect=""
if [[ "$2" == --from ]]; then
    [[ -d "${3:-}" ]] || die "--from требует каталог"
    cp -r "$3" "$TMP/pkg"
else
    expect="${2#v}"
    image="ghcr.io/wallettransactions/$SVC-armv6:$expect"
    docker pull -q --platform linux/arm/v6 "$image" >/dev/null || die "нет артефакта $image"
    # FROM scratch: контейнер только создаётся ради docker cp, команда не запускается.
    cid="$(docker create --platform linux/arm/v6 "$image" /none)"
    mkdir "$TMP/pkg"
    for f in "$BIN" openapi.yaml vendor; do docker cp -q "$cid:/$f" "$TMP/pkg/"; done
    [[ -z "$MIG_DIR" ]] || docker cp -q "$cid:/migrations" "$TMP/pkg/"
fi
[[ -s "$TMP/pkg/$BIN" ]] || die "в артефакте нет $BIN"
# В контейнере Jenkins readelf нет; артефакты ghcr уже проверил CI.
if command -v readelf >/dev/null; then
    attrs="$(readelf -A "$TMP/pkg/$BIN")"
    grep -q "Tag_CPU_arch: v6" <<< "$attrs" || die "$BIN собран не под ARMv6"
elif [[ -z "$expect" ]]; then
    die "--from требует readelf (binutils)"
fi

[[ -s "$SECRETS/$SVC.env" ]] || die "нет $SECRETS/$SVC.env — запустите make-env.sh"
cp "$SECRETS/$SVC.env" "$TMP/pkg/service.env"
cp "$HERE/systemd/$UNIT.service" "$TMP/pkg/unit.service"
if [[ "$SVC" == google-auth ]]; then
    cp "$(cat "$SECRETS/jwt_key_path")" "$TMP/pkg/jwt_signing_key.pem"
fi

# tar одним потоком: быстрее сотен файлов через scp, каталог на Pi сразу 700.
stage="stage-$SVC"
tar -C "$TMP/pkg" -cz --owner=0 --group=0 . | pi "rm -rf ~/$stage && mkdir -m 700 ~/$stage && tar -C ~/$stage -xz"

if [[ -n "$MIG_DIR" ]]; then
    # Миграции — ролью migrator: права сервисам выдаются по умолчанию именно на её объекты.
    # Пароли идут через stdin, не в аргументах (их видно в ps).
    {
        db_value MIGRATOR_POSTGRES_PASSWORD
        if [[ "$SVC" == wallet-api ]]; then db_value READER_POSTGRES_PASSWORD; else echo; fi
    } | pi "set -euo pipefail
        read -r PGPASSWORD; read -r reader; export PGPASSWORD
        dir=/opt/wallet/migrations/$MIG_DIR
        sudo install -d -m 755 \$dir
        sudo cp ~/$stage/migrations/*.sql \$dir/ && sudo chmod 644 \$dir/*.sql
        url='postgres://$(db_value MIGRATOR_POSTGRES_USER)@127.0.0.1:5432/$(db_value "${DB_KEY}_POSTGRES_DB")?sslmode=disable'
        /usr/local/bin/migrate -path \$dir -database \"\$url\" up
        if [ -n \"\$reader\" ]; then
            printf \"ALTER ROLE wallet_reader PASSWORD '%s';\n\" \"\$reader\" | psql -v ON_ERROR_STOP=1 -q -h 127.0.0.1 -U '$(db_value MIGRATOR_POSTGRES_USER)' '$(db_value WALLET_POSTGRES_DB)'
        fi"
fi

# Весь блок под одним sudo: на Pi 1 каждый отдельный вызов sudo стоит около секунды.
pi "sudo bash -s -- \"\$HOME/$stage\" '$SVC' '$BIN' '$UNIT' '$USR' '$PORT' '$expect'" <<'REMOTE'
set -euo pipefail
STAGE=$1 SVC=$2 BIN=$3 UNIT=$4 USR=$5 PORT=$6 EXPECT=$7
cd "$STAGE"
id "$USR" >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin "$USR"
install -d -m 755 /opt/wallet/bin "/opt/wallet/$SVC/vendor" /etc/wallet
had_prev=0
if [[ -f /opt/wallet/bin/$BIN ]]; then
    cp -p "/opt/wallet/bin/$BIN" "/opt/wallet/bin/$BIN.prev"; had_prev=1
fi
install -m 755 "$BIN" "/opt/wallet/bin/$BIN"
install -m 644 openapi.yaml "/opt/wallet/$SVC/openapi.yaml"
rm -rf "/opt/wallet/$SVC/vendor/swagger-ui"
cp -r vendor/swagger-ui "/opt/wallet/$SVC/vendor/swagger-ui"
chmod -R a+rX "/opt/wallet/$SVC"
install -m 600 -o root -g root service.env "/etc/wallet/$SVC.env"
if [[ -f jwt_signing_key.pem ]]; then
    install -m 600 -o "$USR" -g "$USR" jwt_signing_key.pem /etc/wallet/jwt_signing_key.pem
fi
install -m 644 unit.service "/etc/systemd/system/$UNIT.service"
cd / && rm -rf "$STAGE"
systemctl enable systemd-time-wait-sync.service >/dev/null 2>&1 || true
systemctl daemon-reload
systemctl enable "$UNIT.service" >/dev/null 2>&1

# up — /healthz отвечает и /version называет ожидаемую сборку (EXPECT пуст — любую).
up() {
    local v
    for _ in $(seq 20); do
        if curl -fs -m 5 -o /dev/null "http://127.0.0.1:$PORT/healthz"; then
            v="$(curl -fs -m 5 "http://127.0.0.1:$PORT/version")"
            echo "$SVC: $v"
            [[ -z "$1" || "$v" == *"\"${1%%-*}\""* ]] && return 0
            echo "ожидалась версия $1" >&2; return 1
        fi
        sleep 2
    done
    echo "$SVC не ответил на /healthz" >&2; return 1
}
systemctl restart "$UNIT.service" || true
if up "$EXPECT"; then
    systemctl show "$UNIT.service" -p MemoryCurrent
    exit 0
fi
journalctl -u "$UNIT.service" -n 15 --no-pager -o cat >&2 || true
if [[ $had_prev == 1 ]]; then
    echo "возвращаю прежний бинарник" >&2
    mv "/opt/wallet/bin/$BIN.prev" "/opt/wallet/bin/$BIN"
    systemctl restart "$UNIT.service" && up "" >&2
fi
exit 1
REMOTE
