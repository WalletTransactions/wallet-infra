#!/bin/bash
# Шифрование дампов на ПК (#148): украденный диск не должен отдать базы.
#
# Дампы шифруются открытым ключом (openssl cms, AES-256-GCM): <база>.dump → <база>.dump.enc.
# Закрытый ключ защищён паролем, который знает только владелец. Пароль забыт — дампы с ПК
# не прочитать; на Pi они лежат без шифрования ещё 14 суток.
# Ключа нет — дампы пишутся как раньше.
#
#   bash infra/env/dump-crypt.sh setup              # создать ключ (спросит пароль)
#   bash infra/env/dump-crypt.sh seal <каталог>     # зашифровать уже лежащие дампы
#   bash infra/env/dump-crypt.sh open <файл.enc> <куда>
#
# Остальное подключают через source: backup.sh, pi-backup-pull.sh, restore.sh, restore-check.sh.

DUMP_KEYS="${WALLET_DUMP_KEYS:-$HOME/.config/wallet-secrets/dumps}"

dump_sealing() { [[ -r "$DUMP_KEYS/recipient.pem" ]]; }

# dump_workdir — временный каталог в памяти: открытый дамп не касается диска.
dump_workdir() { mktemp -d -p "$([[ -d /dev/shm && -w /dev/shm ]] && echo /dev/shm || echo "${TMPDIR:-/tmp}")"; }

# dump_seal <файл> <куда.enc>
dump_seal() {
    openssl cms -encrypt -binary -stream -aes-256-gcm -outform DER -in "$1" -out "$2.tmp" "$DUMP_KEYS/recipient.pem" \
        && openssl cms -cmsout -inform DER -in "$2.tmp" -noout \
        && mv "$2.tmp" "$2" || { rm -f "$2.tmp"; echo "ошибка: не зашифрован $1" >&2; return 1; }
}

# dump_open <файл.enc> <куда>; пароль — в DUMP_PASS (спрашивается один раз).
dump_open() {
    [[ -r "$DUMP_KEYS/private.pem" ]] || { echo "ошибка: нет закрытого ключа $DUMP_KEYS/private.pem" >&2; return 1; }
    if [[ -z "${DUMP_PASS:-}" ]]; then read -rsp "Пароль ключа дампов: " DUMP_PASS < /dev/tty; echo >&2; fi
    DUMP_PASS="$DUMP_PASS" openssl cms -decrypt -binary -inform DER -in "$1" -out "$2" \
        -recip "$DUMP_KEYS/recipient.pem" -inkey "$DUMP_KEYS/private.pem" -passin env:DUMP_PASS \
        || { rm -f "$2"; echo "ошибка: не расшифрован $1 (пароль?)" >&2; return 1; }
}

# dump_plain_dir <каталог копии> — в PLAIN каталог с открытыми дампами: тот же, если они
# не зашифрованы, иначе расшифрованный в памяти (PLAIN_TMP — удалить потом).
dump_plain_dir() {
    PLAIN="$1" PLAIN_TMP=""
    compgen -G "$1/*.dump.enc" > /dev/null || return 0
    PLAIN_TMP="$(dump_workdir)"; PLAIN="$PLAIN_TMP/$(basename "$1")"
    mkdir "$PLAIN"
    local f
    for f in "$1"/*.dump.enc; do dump_open "$f" "$PLAIN/$(basename "$f" .enc)" || return 1; done
    [[ ! -f "$1/SHA256SUMS" ]] || cp "$1/SHA256SUMS" "$PLAIN/"
}

[[ "${BASH_SOURCE[0]}" == "$0" ]] || return 0
set -euo pipefail
umask 077
case "${1:-}" in
    setup)
        [[ ! -e "$DUMP_KEYS/recipient.pem" ]] || { echo "ключ уже есть: $DUMP_KEYS" >&2; exit 1; }
        mkdir -p "$DUMP_KEYS"
        openssl req -x509 -newkey rsa:4096 -sha256 -days 36500 -subj "/CN=wallet-dumps" \
            -keyout "$DUMP_KEYS/private.pem" -out "$DUMP_KEYS/recipient.pem"
        echo "Готово: $DUMP_KEYS. Сохраните private.pem и пароль ОТДЕЛЬНО от этого ПК (менеджер паролей):"
        echo "без них дампы с ПК не прочитать. Прежние дампы: $0 seal <каталог>" ;;
    seal)
        dump_sealing || { echo "нет ключа — сначала setup" >&2; exit 1; }
        find "${2:?каталог}" -type f -name '*.dump' | while read -r f; do
            dump_seal "$f" "$f.enc"; touch -r "$f" "$f.enc"; rm -f "$f"; echo "$f.enc"
        done ;;
    open) dump_open "${2:?файл .enc}" "${3:?куда}" ;;
    *) sed -n '2,14p' "$0"; exit 2 ;;
esac
