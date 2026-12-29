# Входы по паролю в test после перезаливки из prod (#147). Подключается через source.

# test_logins_sql <каталог секретов test> — SQL для базы auth в stdout: хеши паролей prod
# удаляются, вместо них ставятся тестовые из <каталог>/*-user.json:
#   {"email": "...", "password": "...", "role": "user"}
# Пользователь с таким email приехал из prod — его id, роль и данные прежние, меняется только
# пароль. Нет его — создаётся, role (user, support, admin; по умолчанию user) — только тогда.
# Пароли не печатаются и не попадают в аргументы процессов.
test_logins_sql() {
    local dir="$1" iter=600000 f email role salt hash
    local -A seen=()
    echo "BEGIN;"
    echo "TRUNCATE user_passwords;"
    for f in "$dir"/*-user.json; do
        [[ -f "$f" ]] || continue
        email="$(jq -er '.email | strings | ascii_downcase' "$f")" || die "$f: нет email"
        [[ "$email" =~ ^[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z0-9-]+$ ]] || die "$f: недопустимый email"
        [[ -z "${seen[$email]:-}" ]] || die "$f: тот же email уже в ${seen[$email]}"
        seen[$email]="$f"
        role="$(jq -r '.role // "user"' "$f")"
        [[ "$role" =~ ^(user|support|admin)$ ]] || die "$f: role — user, support или admin"
        jq -e '.password | strings | (length >= 10 and length <= 128 and (test("[\r\n]") | not))' "$f" >/dev/null \
            || die "$f: password — одна строка от 10 до 128 символов"
        salt="$(openssl rand -hex 16)"
        # Ключ aes-256 здесь — первые 32 байта PBKDF2-HMAC-SHA256: то, что хранит google-auth
        # (passwords.cpp). `openssl kdf` взял бы пароль только из аргумента.
        hash="$(jq -r '.password' "$f" \
            | openssl enc -aes-256-cbc -pbkdf2 -iter "$iter" -md sha256 -saltlen 16 -S "$salt" -P -pass stdin \
            | sed -n 's/^key=//p')"
        [[ "$hash" =~ ^[0-9A-F]{64}$ ]] || die "$f: openssl не посчитал хеш (нужен OpenSSL 3.2+)"
        cat <<SQL
INSERT INTO users (id, email, name, role_id)
SELECT gen_random_uuid(), '$email', '${email%%@*}', (SELECT id FROM roles WHERE code = '$role')
WHERE NOT EXISTS (SELECT 1 FROM users WHERE lower(email) = '$email');
INSERT INTO user_passwords (user_id, algo, salt, iterations, hash)
SELECT id, 'pbkdf2-sha256', decode('$salt', 'hex'), $iter, decode('$hash', 'hex')
FROM users WHERE lower(email) = '$email' ORDER BY created_at, id LIMIT 1;
SQL
    done
    echo "COMMIT;"
}
