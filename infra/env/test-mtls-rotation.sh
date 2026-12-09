#!/bin/bash
# Проверка ротации CA без docker и контура: временные каталоги секретов и состояния,
# настоящие mtls-init.sh и env_mtls_prepare. Запуск: bash infra/env/test-mtls-rotation.sh
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export WALLET_SECRETS_ROOT="$tmp/secrets" WALLET_STATE_ROOT="$tmp/state"
mkdir -p "$WALLET_SECRETS_ROOT/test" "$WALLET_STATE_ROOT"
chmod 700 "$WALLET_SECRETS_ROOT/test"

fail() { echo "FAIL: $*" >&2; exit 1; }
init() { bash "$here/mtls-init.sh" test "$@" >/dev/null; }
gen="$WALLET_STATE_ROOT/test/generated/mtls"

# prepare — один вызов env_mtls_prepare в свежем процессе (как каждый up.sh).
prepare() {
    bash -c '
        set -euo pipefail
        source "'"$here"'/lib.sh"
        env_init test
        env_setting() { [[ "$1" == WALLET_INTERNAL_MTLS ]] && echo true || true; }
        env_mtls_prepare
    ' 2>/dev/null
}
# check — mtls-check.sh в свежем процессе; печатает код возврата.
check() {
    local rc=0
    env "$@" bash "$here/mtls-check.sh" test >"$tmp/check.out" 2>&1 || rc=$?
    echo "$rc"
}
count_ca() { grep -c 'BEGIN CERTIFICATE' "$gen/$1/ca.pem"; }
verify() { openssl verify -CAfile "$gen/$1/ca.pem" "$gen/$1/tls.crt" >/dev/null 2>&1; }
issuer() { openssl x509 -in "$gen/$1/tls.crt" -noout -issuer_hash; }
cahash() { openssl x509 -in "$1" -noout -subject_hash; }
svcs=(google-auth wallet-api db wallet-gateway prometheus)

init; prepare
old_crt="$WALLET_SECRETS_ROOT/test/mtls-ca/ca.crt"
old_issuer="$(issuer google-auth)"
old_subject="$(openssl x509 -in "$old_crt" -noout -subject)"
for s in "${svcs[@]}"; do [[ "$(count_ca "$s")" == 1 ]] || fail "$s: ожидался один CA"; verify "$s" || fail "$s: нет доверия"; done
echo "ok: обычный режим"

# mtls-check.sh: свежие — 0; срок «половина» больше остатка — 10; меньше 7 дней — 11.
[[ "$(check A=1)" == 0 ]] || fail "check: свежие сертификаты должны дать 0"
grep -q 'google-auth' "$tmp/check.out" || fail "check: нет строки google-auth"
[[ "$(check WALLET_MTLS_DAYS=70)" == 10 ]] || fail "check: порог половины срока должен дать 10"
[[ "$(check WALLET_MTLS_WARN_DAYS=31)" == 11 ]] || fail "check: остаток меньше порога тревоги должен дать 11"
bash "$here/mtls-check.sh" test --log ok >/dev/null 2>&1 || true
grep -q $'\tmtls-renew\t' "$WALLET_STATE_ROOT/test/history" || fail "check --log: нет строки в history"
echo "ok: mtls-check.sh (0 / 10 / 11, history)"

# Шаг 1: --rotate. Сертификаты прежние, ca.pem — два блока.
cp "$gen/google-auth/tls.crt" "$tmp/before.crt"
init --rotate; init --rotate   # повтор безопасен
prepare; prepare
cmp -s "$tmp/before.crt" "$gen/google-auth/tls.crt" || fail "rotate: сертификат перевыпущен раньше времени"
for s in "${svcs[@]}"; do
    [[ "$(count_ca "$s")" == 2 ]] || fail "$s: после --rotate в ca.pem должно быть 2 CA"
    verify "$s" || fail "$s: сертификат старого CA не проходит двойной ca.pem"
done
# Каждый из двух CA по отдельности проверяет только свои сертификаты, двойной — оба.
echo "ok: --rotate, ca.pem из двух CA, сертификаты от старого CA проходят"

# Шаг 2: --switch. Сертификаты от нового CA, ca.pem прежний.
init --switch; prepare
new_crt="$WALLET_SECRETS_ROOT/test/mtls-ca/next/ca.crt"
for s in "${svcs[@]}"; do
    [[ "$(count_ca "$s")" == 2 ]] || fail "$s: после --switch в ca.pem должно быть 2 CA"
    verify "$s" || fail "$s: сертификат нового CA не проходит двойной ca.pem"
    openssl verify -CAfile "$new_crt" "$gen/$s/tls.crt" >/dev/null 2>&1 || fail "$s: не от нового CA"
    ! openssl verify -CAfile "$old_crt" "$gen/$s/tls.crt" >/dev/null 2>&1 || fail "$s: всё ещё от старого CA"
done
[[ "$(issuer google-auth)" != "$old_issuer" ]] || fail "issuer не изменился"
[[ "$(openssl x509 -in "$new_crt" -noout -subject)" != "$old_subject" ]] || fail "у нового CA то же имя, что у старого"
echo "ok: --switch, сертификаты от нового CA проходят двойной ca.pem"

# Откат с --switch: --back возвращает выпуск от старого CA.
init --back; prepare
openssl verify -CAfile "$old_crt" "$gen/google-auth/tls.crt" >/dev/null 2>&1 || fail "--back: сертификат не от старого CA"
verify google-auth || fail "--back: нет доверия"
init --switch; prepare
echo "ok: --back и повторный --switch"

# --abort после --switch запрещён.
bash "$here/mtls-init.sh" test --abort >/dev/null 2>&1 && fail "--abort после --switch должен отказать"
[[ -s "$new_crt" ]] || fail "--abort после --switch удалил новый CA"

# Шаг 3: --finish.
init --finish; prepare
ca="$WALLET_SECRETS_ROOT/test/mtls-ca"
[[ ! -e "$ca/next" ]] || fail "next/ остался"
compgen -G "$ca/old-*/ca.key" >/dev/null || fail "старый CA не сохранён"
for s in "${svcs[@]}"; do
    [[ "$(count_ca "$s")" == 1 ]] || fail "$s: после --finish должен быть один CA"
    verify "$s" || fail "$s: нет доверия после --finish"
done
[[ "$(cahash "$ca/ca.crt")" == "$(issuer google-auth)" ]] || fail "сертификат не от нового основного CA"
echo "ok: --finish"

# --abort до --switch: возвращает обычный режим, сертификаты не пострадали.
init --rotate; prepare
init --abort; prepare
[[ ! -e "$ca/next" ]] || fail "abort: next/ остался"
verify google-auth || fail "abort: нет доверия"
echo "ok: --abort до --switch"

# --finish без --switch отказывает.
init --rotate
bash "$here/mtls-init.sh" test --finish >/dev/null 2>&1 && fail "--finish без --switch должен отказать"
echo "все проверки прошли"
