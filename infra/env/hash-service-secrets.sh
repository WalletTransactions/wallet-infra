#!/usr/bin/env bash
# Секреты сервисов в google-auth.env — хешами (.github-private#22): утечка этого файла не
# позволяет назваться wallet-telegram, wallet-ai или wallet-mcp. Исходные значения берутся из
# env-файлов самих сервисов, там они и остаются. Значения не печатаются. Повтор безопасен.
#
#   infra/env/hash-service-secrets.sh <prod|test>           # sha256:<hex>
#   infra/env/hash-service-secrets.sh <prod|test> --plain   # обратно, перед откатом ниже 1.0.6
#
# Нужен выкатанный google-auth 1.0.6+: старые версии примут хеш за секрет и ответят 401.
# После — `up.sh test`; для prod на Pi — `infra/rpi/make-env.sh --prod` и `install.sh google-auth`.
set -euo pipefail
umask 077

die() { echo "ОШИБКА: $*" >&2; exit 1; }
env="${1:-}" mode="${2:-}"
[[ "$env" == prod || "$env" == test ]] && [[ -z "$mode" || "$mode" == --plain ]] \
    || { echo "usage: hash-service-secrets.sh <prod|test> [--plain]" >&2; exit 2; }
dir="${WALLET_SECRETS_ROOT:-$HOME/.config/wallet-secrets}/$env"
tags="${WALLET_STATE_ROOT:-$HOME/.local/state/wallet-envs}/$env/tags.env"

if [[ -z "$mode" ]]; then
    tag="$(sed -n 's/^GOOGLE_AUTH_TAG=//p' "$tags" | tail -n1)"
    [[ -n "$tag" && "$(printf '%s\n' 1.0.6 "${tag%%-*}" | sort -V | head -n1)" == 1.0.6 ]] \
        || die "в $env google-auth ${tag:-неизвестной версии}, нужен 1.0.6+"
fi

# value <сервис> <ключ> — строка для google-auth.env: хеш или сам секрет.
value() {
    local v
    v="$(sed -n "s/^$2=//p" "$dir/$1.env" | tail -n1)"
    [[ "$v" =~ ^[A-Za-z0-9+/=_-]{32,}$ ]] || die "$dir/$1.env: $2 пуст, короче 32 символов или в кавычках"
    if [[ -n "$mode" ]]; then printf '%s' "$v"; else printf 'sha256:%s' "$(printf '%s' "$v" | sha256sum | cut -c1-64)"; fi
}
tg="$(value wallet-telegram TELEGRAM_SERVICE_SECRET)"
ai="$(value wallet-ai AUTH_EXCHANGE_SECRET)"
mcp="$(value wallet-mcp AUTH_EXCHANGE_SECRET)"

f="$dir/google-auth.env"
for key in TELEGRAM_SERVICE_SECRET TOKEN_EXCHANGE_SECRETS; do
    [[ "$(grep -c "^$key=" "$f")" == 1 ]] || die "$f: нужна ровно одна строка $key"
done
{
    while IFS= read -r line || [[ -n "$line" ]]; do
        case "$line" in
            TELEGRAM_SERVICE_SECRET=*) line="TELEGRAM_SERVICE_SECRET=$tg" ;;
            TOKEN_EXCHANGE_SECRETS=*) line="TOKEN_EXCHANGE_SECRETS=wallet-ai=$ai,wallet-mcp=$mcp" ;;
        esac
        printf '%s\n' "$line"
    done < "$f"
} > "$f.new"
mv "$f.new" "$f"
if [[ -n "$mode" ]]; then echo "$f: секреты сервисов открыты"; else echo "$f: вместо секретов сервисов — хеши"; fi
