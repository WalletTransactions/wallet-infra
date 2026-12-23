#!/bin/bash
# Поднимает стек метрик (Prometheus, Grafana, экспортёры) для обоих контуров.
#
# Использование:
#   bash infra/monitoring/up.sh
#
# Экспортёрам postgres нужна роль мониторинга КАЖДОГО контура — она в
# ~/.config/wallet-secrets/<env>/db.env (WALLET_SECRETS_ROOT переопределяет
# корень, как у infra/env). Скрипт берёт оттуда только три значения на
# контур и отдаёт их compose.yaml как PROD_*/TEST_*: одинаковые имена
# переменных двух db.env через --env-file не развести. Значения не печатает.
#
# Сети wallet-prod/wallet-test создаёт, если их ещё нет (контур поднимается
# позже) — compose.yaml держит их как external.
#
# Пароли Grafana — тоже не из репозитория (он публичный):
# - GRAFANA_ADMIN_PASSWORD — из $SECRETS_ROOT/monitoring.env (нет файла —
#   создаётся со случайным паролем, chmod 600);
# - PERF_READER_POSTGRES_PASSWORD — из db.env контура test (роль perf_reader,
#   источник "Perf History"; тот же пароль роли выставляет migrate.sh test perf).
# После старта пароль admin перезадаётся через grafana cli: переменная
# GF_SECURITY_ADMIN_PASSWORD действует только при создании базы Grafana.
set -euo pipefail

MONITORING_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SECRETS_ROOT="${WALLET_SECRETS_ROOT:-$HOME/.config/wallet-secrets}"

mon_env="$SECRETS_ROOT/monitoring.env"
if [[ ! -f "$mon_env" ]]; then
    echo "==> нет $mon_env — создаю со случайным паролем Grafana"
    ( umask 077; printf 'GRAFANA_ADMIN_PASSWORD=%s\n' "$(openssl rand -hex 16)" > "$mon_env" )
fi
GRAFANA_ADMIN_PASSWORD="$(sed -n 's/^GRAFANA_ADMIN_PASSWORD=//p' "$mon_env" | tail -n1)"
[[ -n "$GRAFANA_ADMIN_PASSWORD" ]] || { echo "ОШИБКА: в $mon_env не задан GRAFANA_ADMIN_PASSWORD" >&2; exit 1; }
export GRAFANA_ADMIN_PASSWORD

PERF_READER_POSTGRES_PASSWORD="$(sed -n 's/^PERF_READER_POSTGRES_PASSWORD=//p' "$SECRETS_ROOT/test/db.env" 2>/dev/null | tail -n1)"
[[ -n "$PERF_READER_POSTGRES_PASSWORD" ]] \
    || { echo "ОШИБКА: в $SECRETS_ROOT/test/db.env не задан PERF_READER_POSTGRES_PASSWORD (см. infra/db/.env.example)" >&2; exit 1; }
export PERF_READER_POSTGRES_PASSWORD

for env in prod test; do
    db_env="$SECRETS_ROOT/$env/db.env"
    [[ -f "$db_env" ]] || { echo "ОШИБКА: нет $db_env (см. infra/env/README.md)" >&2; exit 1; }
    prefix="${env^^}"
    for var in MONITORING_POSTGRES_USER MONITORING_POSTGRES_PASSWORD MIGRATOR_POSTGRES_DB; do
        value="$(sed -n "s/^${var}=//p" "$db_env" | tail -n1)"
        [[ -n "$value" ]] || { echo "ОШИБКА: в $db_env не задан $var" >&2; exit 1; }
        export "${prefix}_${var}=$value"
    done
    # Redis с ACL (WALLET_REDIS_AUTH=compat|on в развёрнутом описании контура, change add-redis-auth):
    # exporter ходит под своим пользователем. Режим выключен — без учётных данных, иначе AUTH к Redis без
    # пароля завершился бы ошибкой.
    STATE_ROOT="${WALLET_STATE_ROOT:-$HOME/.local/state/wallet-envs}"
    redis_mode="$(sed -n 's/^WALLET_REDIS_AUTH=//p' "$STATE_ROOT/$env/infra/infra/env/$env.env" 2>/dev/null | tail -n1)"
    export "${prefix}_REDIS_USER="
    export "${prefix}_REDIS_PASSWORD="
    if [[ "$redis_mode" == "compat" || "$redis_mode" == "on" ]]; then
        exp_env="$SECRETS_ROOT/$env/redis/exporter.env"
        [[ -s "$exp_env" ]] || { echo "ОШИБКА: у контура $env включён Redis с ACL, но нет $exp_env (bash infra/env/redis-init.sh $env)" >&2; exit 1; }
        export "${prefix}_REDIS_USER=$(sed -n 's/^REDIS_USER=//p' "$exp_env" | tail -n1)"
        export "${prefix}_REDIS_PASSWORD=$(sed -n 's/^REDIS_PASSWORD=//p' "$exp_env" | tail -n1)"
    fi
    # TLS до Postgres (add-internal-mtls, задача 9.2): при WALLET_INTERNAL_MTLS=true в развёрнутом описании
    # контура сервер принимает только TLS (pg_hba hostnossl reject). Экспортёры и Grafana (оба на lib/pq и
    # pgx без режима prefer) подключаются с require — шифрование без проверки сервера; выключен — disable.
    mtls_mode="$(sed -n 's/^WALLET_INTERNAL_MTLS=//p' "$STATE_ROOT/$env/infra/infra/env/$env.env" 2>/dev/null | tail -n1)"
    if [[ "$mtls_mode" == "true" ]]; then
        export "${prefix}_PG_SSLMODE=require"
    else
        export "${prefix}_PG_SSLMODE=disable"
    fi
    if ! docker network inspect "wallet-$env" >/dev/null 2>&1; then
        echo "==> создаю сеть wallet-$env"
        docker network create "wallet-$env" >/dev/null
    fi
done

# Задания сервисов для Prometheus: по режиму каждого контура (https и сертификат prometheus при
# взаимном TLS, иначе обычный HTTP). Печатает PROM_*=путь для compose.
while IFS='=' read -r key value; do
    [[ "$key" == PROM_* ]] && export "$key=$value"
done < <(bash "$MONITORING_DIR/gen-scrape-config.sh")
echo "==> scrape-конфиг сервисов: $PROM_SCRAPE_DIR (mTLS: test=${PROM_MTLS_TEST_DIR##*/}, prod=${PROM_MTLS_PROD_DIR##*/})"

if [[ -f "${WALLET_STATE_ROOT:-$HOME/.local/state/wallet-envs}/prod/on-pi" ]]; then
    export PROM_PROD_NETWORK=wallet-satellite_satellite
    # Профиль только прячет сервисы; работавшие до переезда экспортёры нужно убрать.
    docker compose -f "$MONITORING_DIR/compose.yaml" --profile prod-on-pc rm -sf postgres-exporter-prod redis-exporter-prod
else
    export COMPOSE_PROFILES=prod-on-pc
fi
# Сеть стека логов — для источника логов в Grafana. Создаёт её сам compose стека логов,
# контейнер при этом не запускается.
if ! docker network inspect wallet-logging_default >/dev/null 2>&1; then
    docker compose -f "$MONITORING_DIR/../logging/compose.yaml" create opensearch
fi
docker compose -f "$MONITORING_DIR/compose.yaml" up -d --remove-orphans

# Плагин источника логов — один раз, в том grafana-data. Не через GF_INSTALL_PLUGINS: тот
# ходит в интернет при каждом старте, и без сети Grafana не поднялась бы.
OS_PLUGIN=grafana-opensearch-datasource
OS_PLUGIN_VERSION=2.33.1
if ! docker compose -f "$MONITORING_DIR/compose.yaml" exec -T grafana \
        grep -q "\"version\": *\"$OS_PLUGIN_VERSION\"" "/var/lib/grafana/plugins/$OS_PLUGIN/plugin.json" 2>/dev/null; then
    if docker compose -f "$MONITORING_DIR/compose.yaml" exec -T grafana \
            grafana cli plugins install "$OS_PLUGIN" "$OS_PLUGIN_VERSION" >/dev/null; then
        docker compose -f "$MONITORING_DIR/compose.yaml" restart grafana
    else
        echo "ВНИМАНИЕ: плагин $OS_PLUGIN не установлен — дашборд «Логи» не заработает, метрики не затронуты" >&2
    fi
fi

# Пароль admin — из monitoring.env и для уже существующего тома grafana-data.
# Через stdin, не аргументом: аргументы видны в списке процессов.
printf '%s\n' "$GRAFANA_ADMIN_PASSWORD" \
    | docker compose -f "$MONITORING_DIR/compose.yaml" exec -T grafana \
        grafana cli --homepath /usr/share/grafana admin reset-admin-password --password-from-stdin >/dev/null
echo "==> пароль admin Grafana задан из $mon_env"

docker compose -f "$MONITORING_DIR/compose.yaml" ps --format 'table {{.Service}}\t{{.Status}}'
