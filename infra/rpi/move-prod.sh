#!/usr/bin/env bash
# Перенос prod из контура wallet-prod (этот ПК) на Raspberry Pi (спека prod-on-pi).
#
#   infra/rpi/move-prod.sh rehearse                  # репетиция: старый prod работает дальше
#   infra/rpi/move-prod.sh final --confirm ПЕРЕЕЗД   # переезд: старый prod останавливается
#   infra/rpi/move-prod.sh abort --confirm ОТКАТ     # вернуть старый prod
#
# Репетиция заменяет данные на Pi, но оставляет её своего бота и свой ключ JWT; прежние
# базы остаются рядом (<база>_before_restore), прежние сессии — в памяти этого скрипта
# и возвращаются в конце.
#
# abort годится, пока на Pi никто ничего не записал: записанное после переезда в старый
# prod не попадёт, а телефоны удалят у себя операции, которых там нет.
set -euo pipefail
umask 077
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/lib.sh"

MODE="${1:-}"
case "$MODE ${2:-} ${3:-}" in
    "rehearse  " | "final --confirm ПЕРЕЕЗД" | "abort --confirm ОТКАТ") ;;
    *) sed -n '2,7p' "$0"; exit 2 ;;
esac
SECRETS_ROOT="$(dirname "$SECRETS")"
MARKER="${WALLET_STATE_ROOT:-$HOME/.local/state/wallet-envs}/prod/on-pi"
OUT="${WALLET_BACKUP_DIR:-/run/media/ivan/DATA/wallet-backups}/move"
WRITERS="tls-proxy wallet-gateway wallet-telegram wallet-mcp wallet-ai wallet-docs wallet-web wallet-report wallet-api google-auth"
DBS="$(db_value AUTH_POSTGRES_DB) $(db_value WALLET_POSTGRES_DB) $(db_value TELEGRAM_POSTGRES_DB)"

step() { printf '== %3d с: %s\n' "$SECONDS" "$*"; }

# old <сервис> — контейнер старого prod, в том числе остановленный.
old() {
    docker ps -aq --filter label=com.docker.compose.project=wallet-prod \
        --filter "label=com.docker.compose.service=$1" | head -n1 | grep . || die "нет контейнера $1 в wallet-prod"
}
old_psql() { docker exec -i "$(old db)" sh -c 'exec psql -X -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$1"' sh "$1"; }
old_redis() {
    REDISCLI_AUTH="$(sed -n 's/^REDISCLI_AUTH=//p' "$SECRETS_ROOT/prod/redis/admin.env")" \
        docker exec -i -e REDISCLI_AUTH "$(old redis)" redis-cli --user admin "$@"
}
fingerprint() { local db; for db in $DBS; do echo "# $db"; old_psql "$db" < "$HERE/fingerprint.sql"; done; }

# Сессии — JSON [ключ, тип, значение, срок в мс]; неизвестный тип — ошибка, а не пропуск.
LUA_EXPORT='local r={} for _,k in ipairs(redis.call("KEYS","*")) do
  local t=redis.call("TYPE",k).ok local v
  if t=="string" then v=redis.call("GET",k) elseif t=="set" then v=redis.call("SMEMBERS",k)
  else return redis.error_reply("тип "..t) end
  r[#r+1]={k,t,v,redis.call("PEXPIRETIME",k)} end
  if #r==0 then return "[]" end return cjson.encode(r)'
LUA_IMPORT='local d=cjson.decode(ARGV[1]) redis.call("FLUSHDB")
  for _,e in ipairs(d) do
    if e[2]=="string" then redis.call("SET",e[1],e[3]) else for _,m in ipairs(e[3]) do redis.call("SADD",e[1],m) end end
    if e[4]>0 then redis.call("PEXPIREAT",e[1],string.format("%.0f",e[4])) end end
  return redis.call("DBSIZE")'
pi_redis_export() { pi "redis-cli -e --raw EVAL '$LUA_EXPORT' 0"; }
pi_redis_import() { tr -d '\n' | pi "redis-cli -e -x EVAL '$LUA_IMPORT' 0"; }

# push_env — env-файлы и ключ JWT из секретов rpi на Pi. Действуют после перезапуска служб.
push_env() {
    local tmp svc
    tmp="$(mktemp -d)"
    for svc in $SERVICES; do cp "$SECRETS/$svc.env" "$tmp/"; done
    cp "$(cat "$SECRETS/jwt_key_path")" "$tmp/jwt_signing_key.pem"
    tar -C "$tmp" -c --owner=0 --group=0 . | pi 'sudo bash -c "set -euo pipefail; umask 077
        d=\$(mktemp -d); trap \"rm -rf \$d\" EXIT; tar -x -C \$d
        install -m 600 -o root -g root \$d/*.env /etc/wallet/
        own=\$(stat -c %U:%G /etc/wallet/jwt_signing_key.pem)
        install -m 600 -o \${own%:*} -g \${own#*:} \$d/jwt_signing_key.pem /etc/wallet/"'
    rm -rf "$tmp"
}
units() { local s; for s in $SERVICES; do service_vars "$s"; printf '%s ' "$UNIT"; done; }
start_old() { local s; for s in db redis google-auth wallet-api wallet-report wallet-docs wallet-ai wallet-mcp wallet-telegram wallet-web wallet-gateway tls-proxy; do docker start "$(old "$s")" >/dev/null; done; }

pi true || die "Pi недоступна"

if [[ "$MODE" == abort ]]; then
    step "останавливаю сервисы на Pi и возвращаю ей свои секреты"
    pi "sudo systemctl stop $(units)"
    bash "$HERE/make-env.sh" >/dev/null
    push_env
    rm -f "$MARKER"
    step "запускаю старый prod"
    start_old
    echo "Старый prod работает. Службы на Pi остановлены: sudo systemctl start $(units)"
    exit 0
fi

[[ ! -f "$MARKER" ]] || die "prod уже на Pi ($MARKER)"
[[ "$(docker inspect -f '{{.State.Running}}' "$(old db)")" == true ]] || die "база старого prod не запущена"
step "сверяю версии схемы"
for db in $DBS; do
    was="$(old_psql "$db" <<<'\pset format unaligned
\pset tuples_only on
select version from schema_migrations;' | tail -n1)"
    now="$(pi "cd / && sudo -u postgres psql -At -d $db -c 'select version from schema_migrations'")"
    [[ "$was" == "$now" ]] || die "$db: миграция старого prod $was, на Pi $now — сначала выкатить одинаковые версии"
done

if [[ "$MODE" == final ]]; then
    # Jenkins выкатывает из развёрнутых checkout'ов: старые скрипты признака on-pi не знают
    # и подняли бы wallet-prod заново.
    for e in prod test; do
        grep -q 'env_prod_on_pi()' "$(dirname "$MARKER")/../$e/infra/infra/env/lib.sh" 2>/dev/null \
            || die "в контуре $e развёрнут wallet-infra без поддержки prod на Pi — сначала выкатить тег"
    done
    trap 'rc=$?; [[ $rc -eq 0 ]] || echo "ПЕРЕЕЗД НЕ ЗАВЕРШЁН (код $rc). Вернуть старый prod: infra/rpi/move-prod.sh abort --confirm ОТКАТ" >&2' EXIT
    step "останавливаю старый prod, кроме базы и Redis"
    for s in $WRITERS; do docker stop -t 20 "$(old "$s")" >/dev/null; done
    # С этой минуты выкаты и up.sh не поднимут wallet-prod.
    date -Is > "$MARKER"
fi

STAMP="$(date +%Y%m%dT%H%M%S)"
DIR="$OUT/$STAMP"
mkdir -p "$DIR"
step "дамп старого prod → $DIR"
fingerprint > "$DIR/fingerprint"
for db in $DBS; do
    docker exec "$(old db)" sh -c 'exec pg_dump -U "$POSTGRES_USER" -Fc "$1"' sh "$db" > "$DIR/$db.dump"
done
(cd "$DIR" && sha256sum ./*.dump > SHA256SUMS)
# В репетиции кто-то мог записать во время дампа; в переезде — некому.
fingerprint | cmp -s - "$DIR/fingerprint" || die "старый prod изменился во время дампа — повторить"
[[ -z "${CORRUPT_FINGERPRINT:-}" ]] || sed -i '0,/^head|/s/^head|/head|x/' "$DIR/fingerprint"

if [[ "$MODE" == final ]]; then
    step "секреты prod на Pi"
    bash "$HERE/make-env.sh" --prod >/dev/null
    push_env
fi
step "сессии"
sessions="$(old_redis -e --raw EVAL "$LUA_EXPORT" 0)"
[[ "$MODE" == final ]] || kept="$(pi_redis_export)"
want="$(jq length <<<"$sessions")"

step "восстановление на Pi (сверка — до подмены баз)"
EXPECT_FINGERPRINT="$DIR/fingerprint" bash "$HERE/restore.sh" "$DIR" --confirm "$STAMP"
got="$(pi_redis_import <<<"$sessions")"
echo "сессий перенесено: $got из $want"
[[ "$got" =~ ^[0-9]+$ && "$got" -le "$want" && "$got" -ge $((want - 3)) ]] || die "сессии не перенеслись"   # истёкшие за время переноса — не ошибка

if [[ "$MODE" == rehearse ]]; then
    echo "возвращено сессий Pi: $(pi_redis_import <<<"$kept")"
    step "репетиция прошла; вернуть прежние данные Pi: restore.sh с последней копией из wallet-backups/rpi"
    exit 0
fi
step "останавливаю базу и Redis старого prod"
for s in redis db; do docker stop -t 60 "$(old "$s")" >/dev/null; done
# Ключ подписи JWT сменился — спутник перечитывает JWKS.
bash "$HERE/../satellite/up.sh" compose restart wallet-ai wallet-docs
step "prod на Pi. Тома wallet-prod не тронуты"
