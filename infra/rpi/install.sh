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

migrate=no-migrate
if [[ -n "$MIG_DIR" ]]; then
    # Миграции — ролью migrator: права сервисам выдаются по умолчанию именно на её объекты.
    # Пароли идут внутри пакета, не в аргументах (их видно в ps).
    migrate=migrate
    {
        db_value MIGRATOR_POSTGRES_USER
        db_value "${DB_KEY}_POSTGRES_DB"
        db_value MIGRATOR_POSTGRES_PASSWORD
        if [[ "$SVC" == wallet-api ]]; then db_value READER_POSTGRES_PASSWORD; else echo; fi
    } > "$TMP/pkg/db.conf"
fi

# Остальное делает wallet-deploy на Pi: миграции, бинарник, перезапуск, проверка, возврат.
tar -C "$TMP/pkg" -cz --owner=0 --group=0 . | pi_do install "$SVC" "${expect:--}" "$migrate"
