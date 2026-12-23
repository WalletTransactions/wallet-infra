# Выкат одной версии в prod, когда prod живёт на Raspberry Pi (env_prod_on_pi, спека
# release-promotion). Подключается из deploy.sh после pull образа и гейта «digest проверен
# в test»; переменные service, image_tag, version, revision, digest, rollback — оттуда.
#
#   wallet-ai, wallet-docs — спутник на ПК (infra/satellite/up.sh);
#   wallet-web             — статика из образа (infra/rpi/install-web.sh);
#   остальные              — артефакт ARMv6 (infra/rpi/install.sh).
#
# Недоступная Pi и отсутствующий артефакт — ошибка БЕЗ записи в history: release-watch
# упавшие теги не повторяет, а здесь повторить нужно.

# shellcheck source=infra/rpi/lib.sh
source "$WALLET_INFRA_DIR/infra/rpi/lib.sh"

SATELLITE_UP="$WALLET_INFRA_DIR/infra/satellite/up.sh"

# pi_smoke — гейтвей prod отвечает.
pi_smoke() {
    pi 'for i in $(seq 10); do curl -fs -m 10 -o /dev/null http://127.0.0.1:8090/healthz && exit 0; sleep 3; done; exit 1' \
        || { echo "smoke: /healthz гейтвея на Pi не отвечает" >&2; return 1; }
}

# satellite_smoke <сервис> <версия> — /version изнутри контейнера спутника.
satellite_smoke() {
    local json
    json="$(bash "$SATELLITE_UP" compose exec -T "$1" curl -fsS "http://127.0.0.1:${WALLET_SERVICE_PORT[$1]}/version")" || return 1
    echo "    /version $1: $json"
    [[ "$(jq -r .version <<<"$json")" == "$2" ]] || { echo "smoke: $1 отдаёт не версию $2" >&2; return 1; }
}

# mcp_smoke — без токена wallet-mcp обязан ответить 401 (как smoke_extra в deploy.sh).
mcp_smoke() {
    local code
    code="$(pi "curl -s -m 20 -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' \
        --data '{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\"}' http://127.0.0.1:8088/api/mcp/")" || true
    echo "    POST /api/mcp/ без токена: ${code:-нет ответа}"
    [[ "$code" == 401 ]] || { echo "smoke: wallet-mcp без токена ответил ${code:-ничего}, ожидался 401" >&2; return 1; }
}

pi_failed() {
    log_history "$service" "$image_tag" "$digest" "failed, $1"
    die "$service $image_tag не прошёл: $1"
}

deploy_satellite_service() {
    local prev
    prev="$(current_tag "$service")"
    if [[ "$service" == wallet-ai && $rollback -eq 0 ]]; then
        bash "$WALLET_INFRA_DIR/infra/env/backup.sh" prod --label "$service-$image_tag" ai || pi_failed "дамп ai не снят"
    fi
    set_tag "$service" "$image_tag"
    if SATELLITE_MIGRATE=$((1 - rollback)) bash "$SATELLITE_UP" && satellite_smoke "$service" "$version"; then
        return 0
    fi
    [[ -n "$prev" ]] || pi_failed "прежней версии нет"
    set_tag "$service" "$prev"
    SATELLITE_MIGRATE=0 bash "$SATELLITE_UP" || echo "ВНИМАНИЕ: прежний $service $prev тоже не поднялся" >&2
    pi_failed "rolled back to $prev"
}

deploy_web() {
    local prev
    prev="$(current_tag wallet-web)"
    if bash "$WALLET_INFRA_DIR/infra/rpi/install-web.sh" "$image_tag" && pi_smoke; then
        set_tag wallet-web "$image_tag"
        return 0
    fi
    [[ -z "$prev" ]] || bash "$WALLET_INFRA_DIR/infra/rpi/install-web.sh" "$prev" \
        || echo "ВНИМАНИЕ: прежний wallet-web $prev тоже не встал" >&2
    pi_failed "rolled back to ${prev:-ничего}"
}

# Отчёты prod может считать ПК по живой копии базы (спека report-acceleration). На время
# выката их считает Pi: копия и wallet-report на ПК ещё прежние. Файл видит контроллер
# report-accel.py; копию под новую схему базы он потом создаёт сам.
accel_hold() {
    touch "$STATE_DIR/report-accel.hold"
    trap 'rm -f "$STATE_DIR/report-accel.hold"' EXIT
    sleep 11 # контроллер смотрит на файл раз в 5 с
}

# Та же версия wallet-report — на ПК. Не вышло — не беда: версии разные, отчёты считает Pi.
satellite_report() {
    SATELLITE_MIGRATE=0 bash "$SATELLITE_UP" && satellite_smoke wallet-report "$version" \
        || echo "ВНИМАНИЕ: wallet-report $image_tag на ПК не обновлён, отчёты считает Pi" >&2
}

deploy_armv6() {
    local artifact="ghcr.io/wallettransactions/$service-armv6:$image_tag" arm_rev args=()
    docker pull -q --platform linux/arm/v6 "$artifact" >/dev/null || die "артефакта $artifact ещё нет"
    arm_rev="$(docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$artifact")"
    [[ -n "$revision" && "$arm_rev" == "$revision" ]] \
        || die "артефакт ARMv6 собран из коммита '${arm_rev:0:8}', а проверенный образ — из '${revision:0:8}'"

    [[ "$service" != wallet-api && "$service" != wallet-report ]] || accel_hold
    service_vars "$service"
    if [[ $rollback -eq 1 ]]; then
        args=(--no-migrate)
    elif [[ -n "$MIG_DIR" ]]; then
        echo "==> [prod] дамп на Pi перед миграциями"
        pi 'sudo systemctl start wallet-backup.service && ls -1 /var/backups/wallet | tail -n 1' || pi_failed "дамп не снят"
    fi
    # Не поднялся — install.sh сам возвращает прежний бинарник.
    bash "$WALLET_INFRA_DIR/infra/rpi/install.sh" "$service" "$image_tag" "${args[@]}" || pi_failed "прежний бинарник возвращён"
    if ! pi_smoke || { [[ "$service" == wallet-mcp ]] && ! mcp_smoke; }; then
        bash "$WALLET_INFRA_DIR/infra/rpi/rollback.sh" "$service" || echo "ВНИМАНИЕ: прежний бинарник $service не поднялся" >&2
        pi_failed "smoke не прошёл, прежний бинарник возвращён"
    fi
    set_tag "$service" "$image_tag"
    [[ "$service" != wallet-report ]] || satellite_report
    docker rmi "$artifact" >/dev/null 2>&1 || true
}

deploy_to_pi() {
    pi true || die "Pi недоступна — выкат повторится позже"
    case "$service" in
        wallet-ai | wallet-docs) deploy_satellite_service ;;
        wallet-web) deploy_web ;;
        *) deploy_armv6 ;;
    esac
    mark_verified "$digest" "$service" "$image_tag"
    log_history "$service" "$image_tag" "$digest" ok
    prune_images "$service"
    echo "==> [prod] $service $image_tag выкачен"
}
