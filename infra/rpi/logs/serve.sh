#!/usr/bin/env bash
# Единственное, что умеет ключ стека логов (forced command в authorized_keys):
#   follow [курсор]  — журнал сервисов в JSON: всё после курсора и дальше вживую.
# Курсор стёрт новыми записями или перезагрузкой — journalctl начинает с ближайшей по времени.
set -euo pipefail
read -r cmd cursor extra <<< "${SSH_ORIGINAL_COMMAND:-}"
[[ "$cmd" == follow && -z "$extra" ]] || { echo "разрешено только follow [курсор]" >&2; exit 2; }
args=()
if [[ -n "$cursor" ]]; then
    [[ "$cursor" =~ ^[a-z0-9=\;]+$ ]] || { echo "неверный курсор" >&2; exit 2; }
    args=(--after-cursor="$cursor")
fi
exec journalctl -q -u 'wallet-*' -o json --output-fields=MESSAGE,_SYSTEMD_UNIT,UNIT --no-tail -f "${args[@]}"
