#!/bin/bash
# Поднимает спутник prod на ПК: база → миграции ai и docs → сервисы.
#
#   infra/satellite/up.sh                  # поднять или обновить (служба wallet-satellite)
#   infra/satellite/up.sh compose <...>    # docker compose спутника: ps, logs, stop...
#
# Теги wallet-ai и wallet-docs — из tags.env контура prod, секреты — из
# ~/.config/wallet-secrets/prod. Скрипт их только читает.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SECRETS="${WALLET_SECRETS_ROOT:-$HOME/.config/wallet-secrets}/prod"
TAGS="${WALLET_STATE_ROOT:-$HOME/.local/state/wallet-envs}/prod/tags.env"
die() { echo "ошибка: $*" >&2; exit 1; }
[[ -f "$SECRETS/db.env" ]] || die "нет $SECRETS/db.env"
[[ -f "$TAGS" ]] || die "нет $TAGS"

set -a
# shellcheck disable=SC1091
source "$ROOT/infra/satellite/satellite.env"
WALLET_SECRETS_DIR="$SECRETS"
set +a

NET="$(dirname "$TAGS")/satellite.net"
if ! command -v tailscale >/dev/null && [[ -f "$NET" ]]; then
    # Контейнер Jenkins: адреса — от последнего запуска на самом ПК.
    source "$NET"
else
    # После загрузки ПК Tailscale получает адрес не сразу, а порты вешаются на него.
    for _ in $(seq 60); do
        PC_IP="$(tailscale ip -4 2>/dev/null | head -n1)" && [[ -n "$PC_IP" ]] && ip -4 -o addr | grep -qF " $PC_IP/" && break
        PC_IP=""
        sleep 2
    done
    [[ -n "$PC_IP" ]] || die "Tailscale не поднялся за 2 минуты"
    PI_IP="${PI_IP:-$(tailscale ip -4 "$PI_NODE")}" || die "узла $PI_NODE нет в Tailscale"
    printf 'PC_IP=%s\nPI_IP=%s\n' "$PC_IP" "$PI_IP" > "$NET"
fi
export PC_IP PI_URL="http://$PI_IP:$PI_PORT"

dc() {
    docker compose --project-directory "$ROOT" -f "$ROOT/compose.satellite.yaml" \
        --env-file "$SECRETS/db.env" --env-file "$TAGS" "$@"
}
if [[ "${1:-}" == compose ]]; then
    shift
    dc "$@"
    exit
fi

dc up -d --wait db
# Роли и базы. Не через initdb.d: git при смене ветки пересоздаёт файл, и он пропадал
# бы из работающего контейнера. Секретов в тексте нет, они в окружении контейнера.
dc exec -T db sh -c "$(cat "$ROOT/infra/satellite/init-db.sh")" </dev/null

# migrate <ключ базы> <сервис> — миграции из образа сервиса, как infra/env/migrate.sh.
migrate() {
    local image volume rc=0
    image="$(dc config --images "$2" | grep "/$2:")"
    volume="wallet-satellite-migrations-$1-$$"
    docker volume create "$volume" >/dev/null
    docker run --rm --user 0 --entrypoint cp -v "$volume:/dst" "$image" -r /migrations/. /dst/ || rc=$?
    # URL с паролем — через окружение, не аргументом: аргументы видны в ps.
    [[ $rc -ne 0 ]] || (
        set -a
        # shellcheck disable=SC1091
        source "$SECRETS/db.env"
        set +a
        db="${1^^}_POSTGRES_DB"
        export DB_URL="postgres://$MIGRATOR_POSTGRES_USER:$MIGRATOR_POSTGRES_PASSWORD@db:5432/${!db}?sslmode=disable"
        docker run --rm --network wallet-satellite_satellite -e DB_URL -v "$volume:/migrations:ro" --entrypoint sh \
            docker.io/migrate/migrate:v4.18.3@sha256:39b59b389634e43bb3f2d4e94bc1edef0775ec2a9a3540ce6a2cf330e5daae55 -c 'exec migrate -path=/migrations -database "$DB_URL" up'
    ) || rc=$?
    docker volume rm -f "$volume" >/dev/null
    [[ $rc -eq 0 ]] || die "миграции $1 не прошли"
}
# SATELLITE_MIGRATE=0 — откат версии (deploy-pi.sh): миграции не откатываются.
if [[ "${SATELLITE_MIGRATE:-1}" == 1 ]]; then
    migrate ai wallet-ai
    migrate docs wallet-docs
fi

dc up -d --wait
dc ps --format '{{.Name}} {{.Status}}'
