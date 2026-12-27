## Why
test делил секреты с prod и слушал домашнюю сеть (#147); дампы и `.env` лежали
на диске без шифрования и прав (#148); ПК открывал в LAN служебные порты и SSH
по паролю (#149).

## What Changes
- test: свои `TELEGRAM_SERVICE_SECRET` и `INDEX_TOKEN`; мёртвые строки
  подключения к базам убраны; `:8444` — только в тайнете.
- `shared-secrets.sh` находит общие секреты test и prod по хэшам.
- `dump-crypt.sh`: дампы на ПК шифруются открытым ключом; включает владелец.
- `infra/pc/setup-host.sh`: фаервол со стороны LAN и SSH только по ключу;
  запускает владелец.
- Проектные `.env` перенесены с NTFS в `~/.config/wallet-secrets/dev`.

## Capabilities
### New Capabilities
- `pc-host`: что ПК открывает в домашнюю сеть.
### Modified Capabilities
- `deployment-environments`: секреты и адрес test.
- `prod-backup`: шифрование копий на ПК.

## Impact
Не входит: свой Google OAuth client у test (отложено владельцем), шифрование
дисков целиком, второй ключ LM Studio (выпускается в её интерфейсе).
