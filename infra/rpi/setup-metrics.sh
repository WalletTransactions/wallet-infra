#!/usr/bin/env bash
# CPU, память и сеть самой Pi для Prometheus на ПК: node-exporter на loopback платы.
# Наружу его и /metrics сервисов отдаёт nginx, только ПК (nginx/pc-link.conf.in).
#
#   bash infra/rpi/setup-metrics.sh && bash infra/rpi/setup-pc-link.sh
set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

pi 'sudo bash -s' <<'REMOTE'
set -euo pipefail
# Настройки — до установки: пакет сразу запускает службу, а по умолчанию она слушает все
# адреса. Сборщики только нужные дашборду: ядро у платы одно.
cat > /etc/default/prometheus-node-exporter <<'CONF'
ARGS="--web.listen-address=127.0.0.1:9100 --collector.disable-defaults --collector.cpu --collector.meminfo --collector.netdev --collector.loadavg --collector.filesystem --collector.diskstats --collector.time --collector.uname"
CONF
if ! dpkg -s prometheus-node-exporter >/dev/null 2>&1; then
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends \
        -o Dpkg::Options::=--force-confold prometheus-node-exporter
fi
systemctl restart prometheus-node-exporter
sleep 2
systemctl is-active prometheus-node-exporter
ss -ltn | awk '/:9100 / { print $4 }'
REMOTE
