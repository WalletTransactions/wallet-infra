#!/bin/bash
# Срок сертификатов mTLS контура (issue wallet-infra#91). Ничего не меняет.
#
#   bash infra/env/mtls-check.sh <prod|test>               срок каждого сертификата + код возврата
#   bash infra/env/mtls-check.sh <prod|test> --log <итог>  то же и строка `mtls-renew` в history
#
# Код возврата: 0 — всё свежее (или mTLS выключен); 10 — пора перевыпускать (`up.sh <env>`);
# 11 — пора, и у какого-то сертификата осталось меньше WALLET_MTLS_WARN_DAYS (7) дней, то есть
# перевыпуск не сработал; 1 — ошибка. Тот же порог, что в mtls.sh (_mtls_needs_issue).
# `--log ok|failed` пишет в history контура: время, mtls-renew, «<минимум дней>d», -, итог
# (его вызывает job env-cert-renew после перевыпуска). Код возврата — по проверке, не по --log.
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

env_init "${1:-}"
log=""
if [[ "${2:-}" == "--log" ]]; then
    log="${3:-}"
    [[ "$log" == "ok" || "$log" == "failed" ]] || die "mtls-check: --log ok|failed"
elif [[ -n "${2:-}" ]]; then
    die "mtls-check: неизвестный аргумент '$2' (--log ok|failed)"
fi

if env_prod_on_pi; then
    echo "prod на Raspberry Pi — сертификатов mTLS нет"
    exit 0
fi

rc=0
env_mtls_check || rc=$?
if [[ -n "$log" ]]; then
    log_history mtls-renew "${WALLET_MTLS_MIN_DAYS:-0}d" - "$log"
fi
exit "$rc"
