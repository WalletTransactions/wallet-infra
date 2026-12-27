## 1. test и секреты
- [x] 1.1 Свои `TELEGRAM_SERVICE_SECRET` и `INDEX_TOKEN` у test, `shared-secrets.sh`
- [x] 1.2 `WALLET_TLS_BIND` — адрес тайнета
- [ ] 1.3 Владелец: отдельный ключ LM Studio для test
- [ ] 1.4 На test после rc: `:8444` отвечает в тайнете и не отвечает в LAN

## 2. Дампы и .env
- [x] 2.1 `dump-crypt.sh`, backup, pull, восстановление
- [x] 2.2 `.env` перенесены с NTFS
- [ ] 2.3 Владелец: `dump-crypt.sh setup` и `seal` прежних дампов

## 3. Хост
- [x] 3.1 `infra/pc/setup-host.sh`, прогон в изолированной сети
- [ ] 3.2 Владелец: применить и оставить (`--keep`)
