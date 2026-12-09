## Why

Сертификаты сервисов живут 30 дней, а `mtls.sh` перевыпускает их только при `up.sh` или выкате. Без выкатов дольше 30 дней внутренний mTLS контура перестанет работать. Задача: [wallet-infra#91](https://github.com/WalletTransactions/wallet-infra/issues/91).

## What Changes

- `infra/env/mtls-check.sh <env> [--log ok|failed]` — срок каждого сертификата, код возврата 0/10/11/1; `env_mtls_check` в `mtls.sh` с тем же порогом, что `_mtls_needs_issue`.
- Job Jenkins `env-cert-renew` (BuildPlatform): раз в сутки для test и prod — проверка, при необходимости `up.sh`, строка `mtls-renew` в `history`, красный статус, если после перевыпуска осталось меньше 7 дней.
- README: описание job и ручной проверки; снята оговорка «между выкатами не больше ~15 дней».

## Impact

`wallet-infra` (скрипты, README), BuildPlatform (job). Выкаты не затронуты: `up.sh` на свежих сертификатах — no-op.
