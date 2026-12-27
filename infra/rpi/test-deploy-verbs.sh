#!/usr/bin/env bash
# Проверка wallet-deploy без Pi: контейнер с sshd, sudo и ключом под forced command;
# systemctl, migrate, psql, pg_dump, nginx — заглушки, «сервис» — скрипт на Python.
#   bash infra/rpi/test-deploy-verbs.sh
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
T="$(mktemp -d)"; C="wallet-deploy-test-$$"
trap 'docker rm -f "$C" >/dev/null 2>&1; rm -rf "$T"' EXIT
fail=0
check() { if [[ "$2" == "$3" ]]; then echo "ok    $1"; else echo "FAIL  $1: '$2', ожидалось '$3'"; fail=1; fi; }

docker run -d --name "$C" -p 127.0.0.1::22 -e WALLET_DEPLOY_POLL=0.2 debian:bookworm-slim sleep 600 >/dev/null
docker exec "$C" sh -c 'apt-get update -qq && apt-get install -y -qq openssh-server sudo curl python3-minimal >/dev/null' 2>/dev/null >/dev/null
docker exec -i "$C" bash -s <<'IN'
set -e
useradd -m ivan; echo 'ivan ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/ivan
echo 'Defaults env_keep += "WALLET_DEPLOY_POLL"' >> /etc/sudoers.d/ivan
mkdir -p /run/sshd /var/backups/wallet/20260101T000000 /etc/nginx /opt/wallet
cat > /usr/local/bin/systemctl <<'S'
#!/bin/bash
echo "systemctl $*" >> /tmp/calls
[[ "$1" == restart ]] || { [[ "$1" != is-active ]] || echo active; exit 0; }
case "$2" in
  wallet-google-auth.service) pkill -f /opt/wallet/bin/google_auth; setsid /opt/wallet/bin/google_auth >/dev/null 2>&1 9>&- < /dev/null & ;;
  nginx.service) pkill -f web8083; cd /opt/wallet/wallet-web/site; cp ../version.json.in version.json; setsid python3 -c 'import http.server as h;h.test(h.SimpleHTTPRequestHandler,port=8083) #web8083' >/dev/null 2>&1 9>&- < /dev/null & ;;
esac; sleep 0.5
S
for b in migrate psql pg_dump; do printf '#!/bin/bash\necho "%s $* user=$(id -un)" >> /tmp/calls\n[ %s != pg_dump ] || echo DUMP\n' $b $b > /usr/local/bin/$b; done
printf '#!/bin/bash\necho nginx ok\n' > /usr/local/bin/nginx; printf '#!/bin/bash\n' > /usr/local/bin/journalctl
chmod 755 /usr/local/bin/*; touch /tmp/calls; chmod 666 /tmp/calls
IN
ssh-keygen -q -t ed25519 -N '' -f "$T/owner"; mkdir -p "$T/s/deploy"; ssh-keygen -q -t ed25519 -N '' -f "$T/s/deploy/id_ed25519"
port="$(docker port "$C" 22 | sed 's/.*://')"
# Строка ключа — та же, что пишет setup-deploy-key.sh.
line="$(sed -n "s/^printf 'restrict,from=\"%s\",\(command=.*\) %s.n' .*/\1/p" "$HERE/setup-deploy-key.sh" | sed 's/\\\\/\\/g')"
[[ "$line" == command=* ]] || { echo "не нашёл command= в setup-deploy-key.sh"; exit 1; }
{ echo "$(cat "$T/owner.pub")"; echo "restrict,$line $(cat "$T/s/deploy/id_ed25519.pub")"; } \
    | docker exec -i "$C" sh -c 'mkdir -m 700 ~ivan/.ssh; cat > ~ivan/.ssh/authorized_keys; chmod 600 ~ivan/.ssh/authorized_keys; chown -R ivan ~ivan/.ssh; passwd -d ivan >/dev/null; echo "SetEnv WALLET_DEPLOY_POLL=0.2" >> /etc/ssh/sshd_config; /usr/sbin/sshd'
for u in pi-deploy pi-owner; do
    printf 'Host %s\n HostName 127.0.0.1\n Port %s\n User ivan\n IdentityFile %s\n IdentitiesOnly yes\n StrictHostKeyChecking no\n UserKnownHostsFile /dev/null\n LogLevel ERROR\n BatchMode yes\n' \
        "$u" "$port" "$([[ $u == pi-owner ]] && echo "$T/owner" || echo "$T/s/deploy/id_ed25519")"
done > "$T/s/deploy/ssh_config"
sleep 1

# Секреты и пакет.
export SECRETS="$T/s" PI_KEY=/nonexistent
printf 'MIGRATOR_POSTGRES_USER=migrator\nMIGRATOR_POSTGRES_PASSWORD=mpass\nAUTH_POSTGRES_DB=google_auth\nDUMPER_POSTGRES_USER=dumper\nDUMPER_POSTGRES_PASSWORD=dpass\n' > "$T/s/db.env"
echo 'X=1' > "$T/s/google-auth.env"; echo KEY > "$T/key"; echo "$T/key" > "$T/s/jwt_key_path"
pkg() { # pkg <каталог> <версия>
    mkdir -p "$1/vendor/swagger-ui" "$1/migrations"; echo o > "$1/openapi.yaml"; echo s > "$1/vendor/swagger-ui/a.js"; echo 'select 1;' > "$1/migrations/1.up.sql"
    printf '#!/usr/bin/python3\nimport http.server as h\nclass H(h.BaseHTTPRequestHandler):\n def do_GET(s):\n  s.send_response(200);s.end_headers();s.wfile.write(b"{\\"version\\":\\"%s\\"}")\nh.HTTPServer(("127.0.0.1",8080),H).serve_forever()\n' "$2" > "$1/google_auth"
}
mkdir "$T/bin"; printf '#!/bin/sh\necho "Tag_CPU_arch: v6"\n' > "$T/bin/readelf"; chmod +x "$T/bin/readelf"; export PATH="$T/bin:$PATH"
on() { docker exec "$C" sh -c "$1"; }
dep() { ssh -F "$T/s/deploy/ssh_config" pi-deploy "$@"; }
rc() { local r=0; "$@" >"$T/out" 2>&1 || r=$?; echo $r; }

# Диспетчер ещё не установлен.
check "без диспетчера ключ не работает" "$([[ $(rc dep ping < /dev/null) != 0 ]] && echo нет)" нет
sed "s#pi() { ssh -i .*#pi() { ssh -F '$T/s/deploy/ssh_config' pi-owner \"\$@\"; }#" "$HERE/lib.sh" > "$T/lib-owner.sh"
mkdir "$T/rpi"; cp -r "$HERE/." "$T/rpi/"; cp "$T/lib-owner.sh" "$T/rpi/lib.sh"
check "setup-deploy-verbs.sh" "$(PI_KEY="$T/owner" rc bash "$T/rpi/setup-deploy-verbs.sh")" 0
check "ping" "$(dep ping < /dev/null | cut -d' ' -f1)" wallet-deploy

pkg "$T/p1" 1.0.0; pkg "$T/p2" 2.0.0
check "install 1.0.0" "$(rc bash "$HERE/install.sh" google-auth --from "$T/p1")" 0
check "сервис отвечает 1.0.0" "$(on 'curl -s 127.0.0.1:8080/version')" '{"version":"1.0.0"}'
check "миграции не под root" "$(on "grep '^migrate' /tmp/calls | tail -1 | grep -o 'user=.*'")" user=nobody
check "ключ JWT у сервиса" "$(on 'stat -c "%a %U" /etc/wallet/jwt_signing_key.pem')" "600 wallet-auth"
check "env закрыт" "$(on 'stat -c "%a %U" /etc/wallet/google-auth.env')" "600 root"
check "временных файлов нет" "$(on 'ls /var/lib/wallet-deploy | wc -l')" 0
check "install 2.0.0" "$(rc bash "$HERE/install.sh" google-auth --from "$T/p2")" 0
check "rollback" "$(rc bash "$HERE/rollback.sh" google-auth)" 0
check "после отката 1.0.0" "$(on 'curl -s 127.0.0.1:8080/version')" '{"version":"1.0.0"}'
# Версия не та, что ждали: прежний бинарник возвращается.
send() { tar -C "$1" -cz --owner=0 --group=0 . | dep "${@:2}"; }
full() { cp -r "$1" "$2"; echo 'X=1' > "$2/service.env"; cp "$HERE/systemd/wallet-google-auth.service" "$2/unit.service"; }
full "$T/p2" "$T/bad"
check "не та версия — отказ" "$(rc send "$T/bad" install google-auth 3.0.0 no-migrate)" 1
check "вернулся прежний" "$(on 'curl -s 127.0.0.1:8080/version')" '{"version":"1.0.0"}'
check "dump" "$(source "$HERE/lib.sh"; source "$HERE/../env/pg-transfer.sh"; pi_dump google_auth)" DUMP
check "backup" "$(dep backup < /dev/null)" 20260101T000000

# web
mkdir -p "$T/w/site"; echo '<x>' > "$T/w/site/index.html"; echo '{"version":"1.2.3"}' > "$T/w/version.json.in"; echo '{}' > "$T/w/config.json"
cp "$HERE/nginx/wallet-web.conf" "$HERE/nginx/version-json.sh" "$HERE/systemd/nginx-wallet-web.conf" "$T/w/"
check "web" "$(rc send "$T/w" web 1.2.3-rc.1)" 0
echo 'user root;' > "$T/w/wallet-web.conf"; check "чужой конфиг nginx" "$(rc send "$T/w" web 1.2.3)" 2

# Попытки выйти за пределы команд.
for c in 'sudo id' 'bash' 'ping; id' 'ping $(id)' 'install google-auth 1.0.0' 'install ../x - migrate' 'rollback nginx' 'dump a;b' ''; do
    check "отказ: '$c'" "$(rc dep "$c" < /dev/null | sed 's/255/2/')" 2
    check "  и без id" "$(grep -c uid= "$T/out")" 0
done
full "$T/p2" "$T/e1"; sed -i 's/^User=.*/User=root/' "$T/e1/unit.service"
check "юнит с User=root" "$(rc send "$T/e1" install google-auth - no-migrate)" 2
full "$T/p2" "$T/e2"; rm "$T/e2/openapi.yaml"; ln -s /etc/shadow "$T/e2/openapi.yaml"
check "симлинк в пакете" "$(rc send "$T/e2" install google-auth - no-migrate)" 2
full "$T/p2" "$T/e3"; printf 'migrator\ngoogle_auth\np\nx'"'"'; DROP\n' > "$T/e3/db.conf"
check "кавычка в пароле" "$(rc send "$T/e3" install google-auth - migrate)" 2
check "проброс портов закрыт" "$(timeout 5 ssh -F "$T/s/deploy/ssh_config" -o ExitOnForwardFailure=yes -W 127.0.0.1:8080 pi-deploy < /dev/null >/dev/null 2>&1 && echo открыт || echo закрыт)" закрыт
check "prod после атак цел" "$(on 'curl -s 127.0.0.1:8080/version')" '{"version":"1.0.0"}'
exit $fail
