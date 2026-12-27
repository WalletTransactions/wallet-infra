#!/bin/bash
# Забирает с Raspberry Pi дампы prod, которых ещё нет на ПК (спека prod-backup).
# Запускает Jenkins раз в час; можно и руками: bash infra/env/pi-backup-pull.sh
#
# Куда: ${WALLET_BACKUP_DIR}/rpi/<время>/. Каталог появляется целиком, после сверки
# SHA256SUMS и pg_restore -l. Старше 14 суток удаляются, но 7 последних остаются
# всегда: если Pi умерла, ротация не съест последние копии.
# Ошибка, если самому новому дампу на Pi больше 48 часов.
#
# Ключ умеет только читать дампы; его и ssh_config готовит infra/rpi/setup-backup.sh.
# Есть ключ дампов (dump-crypt.sh) — открытый дамп живёт только в памяти, на диске *.dump.enc.
set -euo pipefail
umask 077
source "$(dirname "${BASH_SOURCE[0]}")/dump-crypt.sh"

SSH_CONFIG="${PI_BACKUP_SSH_CONFIG:-$HOME/.config/wallet-secrets/rpi/backup/ssh_config}"
DEST="${WALLET_BACKUP_DIR:-/run/media/ivan/DATA/wallet-backups}/rpi"
KEEP_DAYS=14
KEEP_MIN=7
MAX_AGE_H=48
STAMP_RE='^[0-9]{8}T[0-9]{6}$'

die() { echo "ошибка: $*" >&2; exit 1; }
remote() { ssh -F "$SSH_CONFIG" pi-backup "$@" < /dev/null; }
epoch() { date -d "${1:0:8} ${1:9:2}:${1:11:2}:${1:13:2}" +%s; }

[[ -f "$SSH_CONFIG" ]] || die "нет $SSH_CONFIG — запустите infra/rpi/setup-backup.sh"
mkdir -p "$DEST"
exec 9> "$DEST/.lock"
flock -n 9 || die "копирование уже идёт"
rm -rf "$DEST"/.partial.*
tmp="$DEST/.partial.$$"
# work — куда распаковать и где проверить; с ключом это память, а не диск.
work="$tmp"
if dump_sealing; then work="$(dump_workdir)"; fi
trap 'rm -rf "$tmp"; [[ "$work" == "$tmp" ]] || rm -rf "$work"' EXIT

list="$(remote list)" || die "Pi недоступна"
newest=""
for stamp in $list; do
    [[ "$stamp" =~ $STAMP_RE ]] || die "неожиданное имя копии"
    newest="$stamp"
    [[ ! -d "$DEST/$stamp" ]] || continue
    # Старше срока хранения не забираем: ротация удалила бы и скачала снова.
    (( $(date +%s) - $(epoch "$stamp") < KEEP_DAYS * 86400 )) || continue
    mkdir "$tmp"
    remote get "$stamp" | tar -x -C "$work" --no-same-owner --no-same-permissions
    (cd "$work/$stamp" && sha256sum --quiet -c SHA256SUMS) || die "$stamp: контрольная сумма не сошлась"
    for dump in "$work/$stamp"/*.dump; do
        docker run --rm -i --network none postgres:17 pg_restore -l < "$dump" > /dev/null \
            || die "$stamp: $(basename "$dump") не читается pg_restore"
    done
    if [[ "$work" != "$tmp" ]]; then
        mkdir "$tmp/$stamp"
        for dump in "$work/$stamp"/*.dump; do
            dump_seal "$dump" "$tmp/$stamp/$(basename "$dump").enc" || die "$stamp: не зашифрован"
        done
        cp "$work/$stamp/SHA256SUMS" "$tmp/$stamp/"
        rm -rf "${work:?}/$stamp"
    fi
    mv "$tmp/$stamp" "$DEST/$stamp"
    rmdir "$tmp"
    echo "новая копия: $DEST/$stamp ($(du -sh "$DEST/$stamp" | cut -f1))"
done

find "$DEST" -maxdepth 1 -type d -name '2*' -printf '%f\n' | sort | head -n "-$KEEP_MIN" | while read -r old; do
    [[ "$old" =~ $STAMP_RE ]] || continue
    if (( $(date +%s) - $(epoch "$old") > KEEP_DAYS * 86400 )); then
        rm -rf "${DEST:?}/$old"
        echo "удалена старая копия: $old"
    fi
done

[[ -n "$newest" ]] || die "на Pi нет ни одного дампа"
age=$(( ($(date +%s) - $(epoch "$newest")) / 3600 ))
(( age <= MAX_AGE_H )) || die "самому новому дампу на Pi ($newest) уже $age ч — служба wallet-backup не работает?"
echo "последний дамп: $newest, возраст $age ч, копий на ПК: $(find "$DEST" -maxdepth 1 -type d -name '2*' | wc -l)"
