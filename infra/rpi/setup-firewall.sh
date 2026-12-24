#!/usr/bin/env bash
# Хостовый фаервол на Pi (wallet-infra#146, п.4): сейчас nftables/ufw выключены,
# защита только через localhost-binding и тайнет. Ставим inet-фильтр input с
# policy drop, пропуская: loopback, established/related, весь трафик с
# tailscale0, udp/41641 (прямые соединения tailscale), ICMP и DHCP-клиент.
# Весь прочий LAN-вход закрывается. SSH и tailscale serve идут через тайнет —
# не затрагиваются.
#
# БЕЗ риска локаута: правила применяются во ВЛОЖЕННУЮ таблицу `inet wallet_fw`
# (таблицы самого tailscale не трогаются) и АВТОМАТИЧЕСКИ откатываются через
# $TIMEOUT секунд, если за это время не подтвердить командой keep. Держи
# ОТДЕЛЬНУЮ SSH-сессию открытой при применении.
#
#   infra/rpi/setup-firewall.sh             # применить с откатом (по умолчанию)
#   TIMEOUT=180 infra/rpi/setup-firewall.sh # другой срок отката
#   infra/rpi/setup-firewall.sh --print     # только показать ruleset, ничего не применять
set -euo pipefail

PI="${PI:-ivan@rpi1.tail5afb65.ts.net}"
PI_KEY="${PI_KEY:-$HOME/.ssh/id_ed25519_rpi1}"
TIMEOUT="${TIMEOUT:-120}"
MODE="${1:-apply}"

RULESET='table inet wallet_fw {
    chain input {
        type filter hook input priority filter; policy drop;

        iif "lo" accept
        ct state established,related accept
        ct state invalid drop

        # Весь тайнет — доверенный (SSH, tailscale serve :8443, репликация).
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

if [[ "$MODE" == "--print" ]]; then
    printf '%s\n' "$RULESET"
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
echo ">>> ОСТАВИТЬ правила (в течение \${TIMEOUT}s):   sudo touch /run/wallet-fw-keep"
echo ">>> Иначе таблица wallet_fw сама снимется (таймер wallet-fw-rollback)."
echo
echo "Чтобы правила переживали перезагрузку (ПОСЛЕ успешной проверки):"
echo "    sudo bash -c 'nft list ruleset > /etc/nftables.conf' && sudo systemctl enable nftables"
REMOTE
