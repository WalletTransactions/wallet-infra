# Уровень логов задан для каждого контура

Задача: [wallet-api#79](https://github.com/WalletTransactions/wallet-api/issues/79) (CWE-532, medium).

## Why

`LOG_LEVEL` был задан только на Raspberry Pi (`make-env.sh`). На test его не было, и сервисы писали debug, включая тела запросов.

## What Changes

- `compose.yaml`: `LOG_LEVEL` у восьми C++-сервисов, по умолчанию `info`.
- `test.env`: явная строка `WALLET_LOG_LEVEL=info`.

## Capabilities

### Modified Capabilities

- `environment-observability` — уровень логов задан для каждого контура.

## Impact

- `prod.env` не менялся: строку добавляет владелец; без неё действует `info` из `compose.yaml`.
- Сервисы test перезапускаются при выкате.
