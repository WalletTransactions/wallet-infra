#!/usr/bin/env bash
# Закрывает ПК со стороны домашней сети (wallet-infra#149). Запускает владелец:
#
#   sudo bash infra/pc/setup-host.sh --print    # показать, ничего не менять
#   sudo bash infra/pc/setup-host.sh            # применить с авто-откатом через 3 минуты
#   sudo bash infra/pc/setup-host.sh --keep     # оставить и включать при загрузке
#   sudo bash infra/pc/setup-host.sh --off      # снять всё
#
# 1. Фаервол: своя таблица nftables `inet wallet_pc_fw`; правила Docker, Tailscale и ufw не
#    трогаются. Новые соединения из LAN — только к LAN_TCP и LAN_UDP; к остальным портам и
#    СКВОЗЬ ПК (в тайнет и сети Docker) — нет. Тайнет, контейнеры и исходящие — как были.
#    Цепочка стоит до DNAT Docker'а: иначе опубликованные порты контейнеров обошли бы её.
# 2. SSH: вход по паролю выключен. Без ключа в authorized_keys скрипт на это не идёт.
#
# По умолчанию из LAN открыты: 22 SSH, 80 ivanpcgate, 32400 Plex и обнаружение Plex/mDNS.
# Закрываются 1234 LM Studio, 5000, 8444 (test) и всё новое. Свой список:
#   sudo LAN_TCP="22 80 5000 32400" bash infra/pc/setup-host.sh
set -euo pipefail

LAN_IF="${LAN_IF:-$(ip -4 route show default | awk '{print $5; exit}')}"
LAN_TCP="${LAN_TCP:-22 80 32400}"
LAN_UDP="${LAN_UDP:-1900 5353 32410 32412 32413 32414}"
TIMEOUT="${TIMEOUT:-180}"
RULES=/etc/wallet-pc-fw.nft
UNIT=/etc/systemd/system/wallet-pc-fw.service
SSHD=/etc/ssh/sshd_config.d/10-wallet-no-password.conf
SSH_USER="${SSH_USER:-${SUDO_USER:-ivan}}"

die() { echo "ошибка: $*" >&2; exit 1; }
[[ -n "$LAN_IF" && "$LAN_IF" != tailscale0 ]] || die "не понял интерфейс LAN, задайте LAN_IF"
ports() { [[ "$1" =~ ^[0-9\ ]+$ ]] || die "порты — числа через пробел: '$1'"; tr -s ' ' ',' <<< "${1% }"; }

ruleset() {
    cat <<NFT
table inet wallet_pc_fw {
    chain from_lan {
        # -150: раньше DNAT Docker'а (-100), но после conntrack (-200).
        type filter hook prerouting priority -150; policy accept;
        iifname != "$LAN_IF" accept
        ct state established,related accept
        meta l4proto { icmp, icmpv6 } accept
        udp sport 67 udp dport 68 accept
        udp dport 41641 accept comment "tailscale напрямую"
        udp dport { $(ports "$LAN_UDP") } accept
        fib daddr type local tcp dport { $(ports "$LAN_TCP") } accept
        drop
    }
}
NFT
}

remove_rules() { nft delete table inet wallet_pc_fw 2>/dev/null || true; }
cancel_rollback() { systemctl stop wallet-pc-fw-rollback.timer 2>/dev/null || true; }

case "${1:-apply}" in
    --print) ruleset; exit 0 ;;
    apply | --keep | --off) [[ $EUID -eq 0 ]] || die "нужен sudo" ;;
    *) die "неизвестный параметр: $1" ;;
esac

if [[ "${1:-}" == --off ]]; then
    cancel_rollback; remove_rules
    systemctl disable wallet-pc-fw.service 2>/dev/null || true
    rm -f "$RULES" "$UNIT" "$SSHD"; systemctl daemon-reload; systemctl reload ssh
    echo "снято"; exit 0
fi

tmp="$(mktemp)"; trap 'rm -f "$tmp"' EXIT
ruleset > "$tmp"
nft -c -f "$tmp"
cancel_rollback; remove_rules
nft -f "$tmp"

if [[ "${1:-}" != --keep ]]; then
    systemd-run --quiet --collect --on-active="${TIMEOUT}s" --unit=wallet-pc-fw-rollback \
        "$(command -v nft)" delete table inet wallet_pc_fw
    echo "Фаервол включён на $TIMEOUT с. Проверьте телевизор, телефон, Plex, SSH."
    echo "Оставить:  sudo bash $0 --keep   (с теми же LAN_TCP и LAN_UDP)"
    exit 0
fi

install -m 644 "$tmp" "$RULES"
cat > "$UNIT" <<CONF
[Unit]
Description=Фаервол ПК со стороны LAN (wallet-infra#149)
Before=network-pre.target docker.service
Wants=network-pre.target
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=$(command -v nft) -f $RULES
ExecStop=$(command -v nft) delete table inet wallet_pc_fw
[Install]
WantedBy=multi-user.target
CONF
systemctl daemon-reload
# Таблица уже применена выше: юнит вступит при следующей загрузке.
systemctl enable wallet-pc-fw.service

home="$(getent passwd "$SSH_USER" | cut -d: -f6)"
if grep -qE '^(ssh-|ecdsa-|sk-)' "$home/.ssh/authorized_keys" 2>/dev/null; then
    printf '# wallet-infra#149\nPasswordAuthentication no\nKbdInteractiveAuthentication no\n' > "$SSHD"
    if sshd -t; then systemctl reload ssh; else rm -f "$SSHD"; die "sshd не принял настройку, вход не менялся"; fi
    sshd -T 2>/dev/null | grep -E '^(password|kbdinteractive)authentication'
else
    echo "ВНИМАНИЕ: у $SSH_USER нет ключа в authorized_keys — вход по паролю оставлен" >&2
fi
echo "готово"
