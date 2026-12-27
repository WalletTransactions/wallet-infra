#!/usr/bin/env bash
# Хостовый фаервол на Pi (wallet-infra#146, пп.4 и 2): сейчас nftables/ufw
# выключены, защита только через localhost-binding и тайнет. Ставим inet-фильтр
# input с policy drop, пропуская: loopback, established/related, весь трафик с
# tailscale0 (КРОМЕ Postgres 5432 — он слушает тайнет-интерфейс ради реплики на
# ПК, но доступен только peer-ПК, не всему тайнету — п.2), udp/41641 (прямые
# соединения tailscale), ICMP и DHCP-клиент.
# Весь прочий LAN-вход закрывается. SSH и tailscale serve идут через тайнет —
# не затрагиваются.
#
# PC_IP — адрес ПК (реплика-peer) в Tailscale, по умолчанию адрес этой машины;
# совпадает с pc_ip в pg_hba (infra/rpi/setup-replication.sh).
#
# БЕЗ риска локаута: правила применяются во ВЛОЖЕННУЮ таблицу `inet wallet_fw`
# (таблицы самого tailscale не трогаются) и АВТОМАТИЧЕСКИ откатываются через
# $TIMEOUT секунд, если за это время не подтвердить командой keep. Держи
# ОТДЕЛЬНУЮ SSH-сессию открытой при применении.
#
#   infra/rpi/setup-firewall.sh             # применить с откатом (по умолчанию)
#   TIMEOUT=180 infra/rpi/setup-firewall.sh # другой срок отката
#   infra/rpi/setup-firewall.sh --keep      # оставить и включать при загрузке; запускать до отката
#   infra/rpi/setup-firewall.sh --print     # только показать ruleset, ничего не применять
set -euo pipefail

PI="${PI:-ivan@rpi1.tail5afb65.ts.net}"
PI_KEY="${PI_KEY:-$HOME/.ssh/id_ed25519_rpi1}"
TIMEOUT="${TIMEOUT:-120}"
MODE="${1:-apply}"

# Адрес ПК (реплика-peer) в тайнете; подставляется в ruleset ниже (@PC_IP@).
PC_IP="${PC_IP:-$(tailscale ip -4)}"
[[ "$PC_IP" =~ ^100\.[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || { echo "PC_IP не адрес Tailscale: '$PC_IP' (задай PC_IP=100.x.y.z)" >&2; exit 1; }

RULESET='table inet wallet_fw {
    chain input {
        type filter hook input priority filter; policy drop;

        iif "lo" accept
        ct state established,related accept
        ct state invalid drop

        # Postgres (логическая репликация) слушает тайнет-интерфейс, но вход на
        # 5432 — только с ПК-peer, не со всего тайнета (#146 п.2). pg_hba уже
        # режет до этого адреса; это тот же запрет на сетевом слое. Правило идёт
        # ДО общего accept ниже, иначе не сработает. IPv6 Postgres на тайнете не
        # слушает (listen_addresses = 127.0.0.1 + IPv4 pi_ip), так что ip saddr
        # (IPv4) покрывает весь реальный доступ к порту.
        iifname "tailscale0" tcp dport 5432 ip saddr != @PC_IP@ drop

        # Весь остальной тайнет — доверенный (SSH, tailscale serve :8443).
        iifname "tailscale0" accept
        # Прямые (NAT-traversal) соединения tailscale.
        udp dport 41641 accept

        meta l4proto icmp accept
        meta l4proto icmpv6 accept
        # DHCP-клиент (аренда LAN-адреса), чтобы Pi не потерял IP со временем.
        udp sport 67 udp dport 68 accept

        # Остальной LAN-вход — молча drop (policy).
    }
}'
RULESET="${RULESET//@PC_IP@/$PC_IP}"

if [[ "$MODE" == "--print" ]]; then
    printf '%s\n' "$RULESET"
    exit 0
fi

# Новое соединение и есть проверка, что SSH через тайнет жив. Сохраняется только своя
# таблица: полный `nft list ruleset` унёс бы и динамические правила Tailscale.
if [[ "$MODE" == "--keep" ]]; then
    printf '%s\n' "$RULESET" | ssh -i "$PI_KEY" -o BatchMode=yes "$PI" '
        set -euo pipefail
        sudo -n nft list table inet wallet_fw >/dev/null || { echo "правил нет: сначала запуск без параметров" >&2; exit 1; }
        sudo -n touch /run/wallet-fw-keep
        sudo -n tee /etc/wallet-fw.nft >/dev/null
        sudo -n nft -c -f /etc/wallet-fw.nft
        sudo -n tee /etc/systemd/system/wallet-fw.service >/dev/null <<UNIT
[Unit]
Description=Фаервол Pi (wallet-infra#146)
Before=network-pre.target
Wants=network-pre.target
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/nft -f /etc/wallet-fw.nft
ExecStop=/usr/sbin/nft delete table inet wallet_fw
[Install]
WantedBy=multi-user.target
UNIT
        sudo -n systemctl daemon-reload
        sudo -n systemctl enable --quiet wallet-fw.service
        echo "правила оставлены, при загрузке включит wallet-fw.service"'
    exit 0
fi

ssh -i "$PI_KEY" -o BatchMode=yes "$PI" "TIMEOUT='$TIMEOUT' bash -s" <<REMOTE
set -euo pipefail
command -v nft >/dev/null || sudo -n DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nftables

tmp="\$(mktemp)"
cat > "\$tmp" <<'NFT'
$RULESET
NFT

# Снести прежнюю версию нашей таблицы (идемпотентность), затем применить.
sudo -n nft list table inet wallet_fw >/dev/null 2>&1 && sudo -n nft delete table inet wallet_fw || true
sudo -n nft -f "\$tmp"
rm -f "\$tmp"
echo "Правила применены. Таблица inet wallet_fw:"
sudo -n nft list table inet wallet_fw | sed 's/^/    /'

# Авто-откат через systemd (переживает разрыв ssh, в отличие от фонового &):
# одноразовый таймер через TIMEOUT c удалит нашу таблицу, если не подтвердить.
sudo -n rm -f /run/wallet-fw-keep
sudo -n systemctl stop wallet-fw-rollback.timer 2>/dev/null || true
sudo -n systemd-run --quiet --collect --on-active="\${TIMEOUT}s" --unit=wallet-fw-rollback \\
    /bin/bash -c '[ -f /run/wallet-fw-keep ] || /usr/sbin/nft delete table inet wallet_fw 2>/dev/null; rm -f /run/wallet-fw-keep'

echo
echo ">>> Проверь из ДРУГОЙ сессии, что тайнет-SSH ещё работает."
echo ">>> ОСТАВИТЬ правила (в течение \${TIMEOUT}s), с ПК:   bash infra/rpi/setup-firewall.sh --keep"
echo ">>> Иначе таблица wallet_fw сама снимется (таймер wallet-fw-rollback)."
REMOTE
