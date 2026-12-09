# Tasks

## 1. Скрипты

- [x] 1.1 `mtls.sh`: двойной `ca.pem`, выпуск от `next/` после метки `issue`, проверка срока нового CA, сообщение о процедуре
- [x] 1.2 `mtls-init.sh`: `--rotate`, `--switch`, `--back`, `--abort`, `--finish`, `--status`, идемпотентность
- [x] 1.3 `infra/env/test-mtls-rotation.sh` — все шаги и откаты без docker

## 2. Документация

- [x] 2.1 README: «Ротация CA», откат, потеря `ca.key`, проверка

## 3. Проверка на test

- [x] 3.1 Ротация на test с k6 `scenario_dashboard_burst.js` на всём протяжении: доверие не терялось (0 TLS-ошибок), но ~50 % 5xx из-за пересоздания контейнеров (`db`); владелец принял как есть (wallet-infra#90), критерий < 1 % снят
- [x] 3.2 `openssl verify` на каждом шаге; серверы nginx/Postgres/Go/Python принимают двойной `ca.pem`
- [x] 3.3 Архивировать change
