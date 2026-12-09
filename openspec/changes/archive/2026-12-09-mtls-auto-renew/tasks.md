# Tasks

- [x] 1.1 `env_mtls_check` в `mtls.sh`, `mtls-check.sh` (коды 0/10/11/1, `--log`), тесты в `test-mtls-rotation.sh`
- [x] 1.2 README: job и ручная проверка, снята оговорка про ~15 дней
- [x] 2.1 BuildPlatform: `jobs/env-cert-renew` (Jenkinsfile + renew.sh), README Jenkins
- [x] 2.2 Job заведён в Jenkins (скрипт одобрен владельцем), билд #2 зелёный: test — свежие, prod — запасной путь `up.sh` (в выкатанном wallet-infra prod ещё нет `mtls-check.sh`)
- [x] 3.1 Проверка на test: убран сертификат `wallet-docs` — перевыпущен только он, `mtls-renew ... ok` в history; красный путь (`WALLET_MTLS_WARN_DAYS=31`) — код 1 и `failed`. Алерт — красный job и `failed` в history (канала Grafana/Telegram нет, решение: оставить так)
- [x] 3.2 Архивировать change
