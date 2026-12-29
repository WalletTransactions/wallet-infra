## 1. test и секреты
- [x] 1.1 Свои `TELEGRAM_SERVICE_SECRET` и `INDEX_TOKEN` у test, `shared-secrets.sh`
- [x] 1.2 `WALLET_TLS_BIND` — адрес тайнета
- [x] 1.3 Владелец: отдельный ключ LM Studio для test
- [x] 1.4 На test после rc: `:8444` отвечает в тайнете и не отвечает в LAN
- [x] 1.5 `test-refresh.sh`: пароли и приглашения prod не остаются в test, входы — из `*-user.json`

## 2. Дампы и .env
- [x] 2.1 `dump-crypt.sh`, backup, pull, восстановление
- [x] 2.2 `.env` перенесены с NTFS
- [x] 2.3 Шифрование дампов и дисков не включаем — решение владельца (#148)

## 3. Хост
- [x] 3.1 `infra/pc/setup-host.sh`, прогон в изолированной сети
- [x] 3.2 Фаервол ПК не применяем — решение владельца (#149)
