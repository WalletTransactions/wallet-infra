## ADDED Requirements

### Requirement: Уровень логов контура
Все C++-сервисы контура SHALL получать `LOG_LEVEL` из `WALLET_LOG_LEVEL`
(`infra/env/<env>.env`), а без этой строки — `info`.

#### Scenario: Строки в настройках контура нет
- **WHEN** контур поднят без `WALLET_LOG_LEVEL`
- **THEN** у всех C++-сервисов `LOG_LEVEL=info`, debug-строк в журнале нет

#### Scenario: Разбор на test
- **WHEN** в `test.env` задано `WALLET_LOG_LEVEL=debug` и настройки выкачены
- **THEN** сервисы пишут debug-строки
