# Proposal

## Why

Prod работает на ПК и недоступен, когда ПК выключен. Нужен prod 24/7 на Raspberry Pi, где уже развёрнут контур `rpi` (`infra/rpi`), а ПК должен добавлять только то, чего Pi не умеет: LLM, wallet-ai и справку.

## What Changes

- **BREAKING** Единственный prod переезжает на Pi: базы, пользователи, MCP-токены, свои иконки, сессии и prod-бот. Адрес для клиентов — `https://rpi1.tail5afb65.ts.net:8443`, только через Tailscale.
- Контур `wallet-prod` на ПК останавливается. Его тома остаются для отката.
- На ПК появляется спутник prod: wallet-ai, wallet-docs и их базы. Когда ПК выключен, работает всё, кроме ИИ и справки.
- На Pi добавляется wallet-mcp.
- Сессии на Pi переживают перезагрузку. Сейчас Redis там ничего не сохраняет, и перезагрузка разлогинила бы всех.
- Бэкап prod снимает сама Pi раз в сутки. ПК забирает копии, когда включён.
- Бинарники ARMv6 собирает GitHub Actions по тому же тегу, что и образы. Локальная сборка под qemu остаётся запасным путём.
- Финальный тег сервиса выкатывается на Pi, а не в `wallet-prod` на ПК.

## Capabilities

### New Capabilities

- `prod-on-pi`: состав prod на Pi, автозапуск, сохранность сессий, точки входа и доступ между Pi и ПК.
- `prod-backup`: ежесуточный бэкап prod без участия ПК, копия на ПК, восстановление и его последствия для телефонов.
- `pc-satellite`: необязательные сервисы prod на ПК и поведение prod, когда ПК выключен.
- `armv6-artifacts`: сборка и публикация артефактов сервисов под ARMv6.

### Modified Capabilities

- `deployment-environments`: prod живёт на Pi без docker, test — на ПК; меняются адреса, изоляция, бот, LLM и приоритет памяти.
- `release-promotion`: финальный тег выкатывает на Pi артефакт ARMv6 того же коммита; откат возвращает прежний бинарник.
- `environment-observability`: логи и метрики prod с Pi в общий стек не собираются.

## Impact

- **wallet-infra**: `infra/rpi` (установка, env, nginx, бэкап, образ сборщика), новый compose спутника, `infra/env/release-watch.sh`, `deploy.sh`, `test-refresh.sh`, README.
- **Репозитории сервисов** (google-auth, wallet-api, wallet-report, wallet-gateway, wallet-mcp, wallet-telegram): job ARMv6 в `release.yml`, очистка пакетов.
- **BuildPlatform** (вне git): `env-deploy`, `env-rollback`, `prod-backup`, `env-cert-renew`.
- **Клиенты**: новый адрес сервера в Android, вебе и MCP-клиентах; второй телефон подключается к Tailscale.
- **Код сервисов** не меняется.
- **Простой** prod на время переезда. Android работает офлайн и досылает операции потом.
