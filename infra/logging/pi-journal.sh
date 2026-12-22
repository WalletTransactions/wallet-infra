#!/bin/sh
# Журнал сервисов prod с Raspberry Pi → файл, который читает Fluent Bit (tail, /pi/*.ndjson).
# Работает, только пока поднят стек логов; пропущенное Pi отдаёт из своего журнала (32 МБ
# в памяти), более старое пропадает. Где остановились — курсор последней целой строки.
set -u
KEYS="$1"
F=/pi/journal.ndjson
MAX=20000000

cursor() { cat "$F.old" "$F" 2>/dev/null | grep '}$' | tail -n1 | sed -n 's/.*"__CURSOR" *: *"\([^"]*\)".*/\1/p'; }
trap 'kill $! 2>/dev/null; exit 0' TERM INT
if [ ! -s "$KEYS/ssh_config" ]; then
    echo "нет ключа к Pi ($KEYS, infra/rpi/setup-logs.sh) — логи с Pi не собираются"
    sleep infinity & wait
fi
touch "$F"
while :; do
    # Обрыв посреди строки: закрываем её, запись придёт заново целиком.
    [ -z "$(tail -c1 "$F")" ] || echo >> "$F"
    if [ "$(stat -c %s "$F")" -gt "$MAX" ]; then mv "$F" "$F.old"; touch "$F"; fi
    c="$(cursor)"
    echo "подключаюсь к Pi, курсор: ${c:-нет, с начала журнала}"
    # Раз в сутки переподключение — чтобы сработала ротация файла.
    timeout 86400 ssh -F "$KEYS/ssh_config" -o ServerAliveInterval=30 -o ServerAliveCountMax=3 \
        pi-logs "follow $c" >> "$F" & wait $!
    echo "соединение закрыто, повтор через 30 с"
    sleep 30 & wait $!
done
