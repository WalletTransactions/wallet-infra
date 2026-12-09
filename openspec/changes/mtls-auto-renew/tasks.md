# Tasks

- [x] 1.1 `env_mtls_check` в `mtls.sh`, `mtls-check.sh` (коды 0/10/11/1, `--log`), тесты в `test-mtls-rotation.sh`
- [x] 1.2 README: job и ручная проверка, снята оговорка про ~15 дней
- [x] 2.1 BuildPlatform: `jobs/env-cert-renew` (Jenkinsfile + renew.sh), README Jenkins
- [ ] 2.2 Job заведён в Jenkins, первый прогон на test и prod — зелёный
- [ ] 3.1 Проверка на test: состарить срок (`WALLET_MTLS_DAYS`), job перевыпускает без выката; алерт (красный job) при остатке < 7 дней
- [ ] 3.2 Архивировать change
