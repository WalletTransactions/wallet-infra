#!/bin/bash
# CA контура для взаимного TLS (openspec/changes/add-internal-mtls, design D2) и его
# ротация без простоя (wallet-infra#90). Выполняется на хосте, не в Jenkins: тот
# монтирует секреты только на чтение, а выкат только читает готовое.
#
#   bash infra/env/mtls-init.sh <prod|test>            создать CA, если его нет
#   bash infra/env/mtls-init.sh <env> --rotate         начать ротацию: новый CA в mtls-ca/next/
#   bash infra/env/mtls-init.sh <env> --switch         выпускать сертификаты от нового CA
#   bash infra/env/mtls-init.sh <env> --finish         завершить: новый CA основной, старый в mtls-ca/old-<дата>/
#   bash infra/env/mtls-init.sh <env> --abort          отменить ротацию до --switch
#   bash infra/env/mtls-init.sh <env> --back           вернуться с --switch на шаг «доверяют обоим»
#   bash infra/env/mtls-init.sh <env> --status         на каком шаге ротация
#
# После --rotate, --switch, --back и --finish применить: `up.sh <env>` (или выкат) — он
# раздаёт ca.pem и перевыпускает сертификаты. Шаги и откат — infra/env/README.md,
# «Ротация CA». Закрытый ключ CA — ~/.config/wallet-secrets/<env>/mtls-ca/ca.key (600),
# в контейнеры не монтируется. Повторный запуск любой команды ничего не ломает.
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

env_init "${1:-}"
action="${2:-}"
dir="$SECRETS_DIR/mtls-ca"

stage() {
    if [[ ! -s "$dir/ca.crt" ]]; then echo "нет CA"
    elif [[ -e "$dir/next/issue" ]]; then echo "switch (ca.pem = старый+новый, сертификаты от нового)"
    elif _mtls_rotating; then echo "rotate (ca.pem = старый+новый, сертификаты от старого)"
    else echo "обычный (один CA)"; fi
}

needs_write() {
    [[ -w "$SECRETS_DIR" ]] || die "mtls-init: каталог секретов $SECRETS_DIR недоступен для записи"
}

case "$action" in
    "")
        _mtls_ca >/dev/null
        echo "CA контура $ENV_NAME: $dir/ca.crt (до $(openssl x509 -in "$dir/ca.crt" -noout -enddate | cut -d= -f2))"
        ;;
    --status)
        echo "CA контура $ENV_NAME: $(stage)"
        ;;
    --rotate)
        needs_write
        [[ -s "$dir/ca.key" && -s "$dir/ca.crt" ]] || die "mtls-init: CA ещё нет — сначала bash infra/env/mtls-init.sh $ENV_NAME"
        if _mtls_rotating; then
            echo "Ротация уже начата ($(stage)); ничего не меняю."
        else
            # Каталог собирается рядом и переименовывается: next/ с ca.crt без ключа не появится.
            rm -rf "$dir/next.tmp"
            _mtls_ca_create "$dir/next.tmp" "$(date +%Y%m%d)"
            mv "$dir/next.tmp" "$dir/next"
            echo "Новый CA создан: $dir/next/ca.crt (до $(openssl x509 -in "$dir/next/ca.crt" -noout -enddate | cut -d= -f2))"
        fi
        echo "Дальше: bash infra/env/up.sh $ENV_NAME (раздаст ca.pem из двух сертификатов), затем --switch."
        ;;
    --switch)
        needs_write
        _mtls_rotating || die "mtls-init: ротация не начата (--rotate)"
        touch "$dir/next/issue"
        echo "Сертификаты будут выпускаться от нового CA. Применить: bash infra/env/up.sh $ENV_NAME, затем --finish."
        echo "Выполняйте --switch только когда предыдущий up.sh/выкат завершён: все контейнеры уже получили двойной ca.pem."
        ;;
    --back)
        needs_write
        _mtls_rotating || die "mtls-init: ротация не начата"
        rm -f "$dir/next/issue"
        echo "Сертификаты снова от старого CA (ca.pem по-прежнему из двух). Применить: bash infra/env/up.sh $ENV_NAME."
        ;;
    --abort)
        needs_write
        _mtls_rotating || { echo "Ротации нет."; exit 0; }
        [[ ! -e "$dir/next/issue" ]] \
            || die "mtls-init: сертификаты уже от нового CA — сначала --back и up.sh, иначе после отмены им не будет доверия"
        rm -rf "$dir/next"
        echo "Ротация отменена, новый CA удалён. Применить: bash infra/env/up.sh $ENV_NAME (ca.pem снова из одного сертификата)."
        ;;
    --finish)
        needs_write
        _mtls_rotating || die "mtls-init: ротация не начата (--rotate)"
        [[ -e "$dir/next/issue" ]] || die "mtls-init: сначала --switch и up.sh: сертификаты сервисов должны быть выпущены новым CA"
        # Сертификаты всех сервисов должны проходить проверку новым CA — иначе после --finish сервисы потеряют доверие.
        gen="${WALLET_GENERATED_DIR:-$STATE_DIR/generated}"
        n=0
        for crt in "$gen"/mtls/*/tls.crt; do
            [[ -e "$crt" ]] || continue
            openssl verify -CAfile "$dir/next/ca.crt" "$crt" >/dev/null 2>&1 \
                || die "mtls-init: $crt выпущен не новым CA — выполните up.sh $ENV_NAME и повторите"
            n=$((n + 1))
        done
        old="$dir/old-$(date +%Y%m%d-%H%M%S)"
        mkdir "$old"
        mv "$dir/ca.key" "$dir/ca.crt" "$old/"
        mv "$dir/next/ca.key" "$dir/next/ca.crt" "$dir/"
        rm -rf "$dir/next"
        echo "Ротация завершена ($n сертификатов проверено). Старый CA: $old/ (после up.sh и проверки его можно удалить)."
        echo "Применить: bash infra/env/up.sh $ENV_NAME (ca.pem из одного нового сертификата)."
        ;;
    *)
        die "mtls-init: неизвестное действие '$action' — допустимо: --rotate, --switch, --back, --abort, --finish, --status"
        ;;
esac
