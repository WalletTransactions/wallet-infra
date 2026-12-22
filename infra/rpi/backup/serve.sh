#!/usr/bin/env bash
# Единственное, что умеет ключ ПК для бэкапов (forced command в authorized_keys):
#   list          — имена каталогов с дампами
#   get <время>   — tar одного каталога
set -euo pipefail
cd /var/backups/wallet
read -r cmd stamp extra <<< "${SSH_ORIGINAL_COMMAND:-}"
[[ -z "$extra" ]] || { echo "лишние аргументы" >&2; exit 2; }
case "$cmd" in
    list) find . -maxdepth 1 -type d -name '2*' -printf '%f\n' | sort ;;
    get)
        [[ "$stamp" =~ ^[0-9]{8}T[0-9]{6}$ && -d "$stamp" ]] || { echo "нет такой копии" >&2; exit 2; }
        exec tar -c "$stamp" ;;
    *) echo "разрешены только list и get <время>" >&2; exit 2 ;;
esac
