# Spec Delta

## MODIFIED Requirements

### Requirement: Два постоянных контура
Стек SHALL работать ровно в двух постоянных контурах. `prod` работает на Raspberry Pi службами systemd без docker, а его необязательные сервисы wallet-ai и wallet-docs — на ПК в compose-проекте `wallet-satellite`. `test` работает на ПК в compose-проекте `wallet-test` с полным набором сервисов: db, redis, google-auth, wallet-api, wallet-report, wallet-ai, wallet-gateway, wallet-web, wallet-telegram. Проект `wallet-prod` на ПК SHALL NOT работать одновременно с prod на Pi.

#### Scenario: Оба контура подняты
- **WHEN** на Pi проверяются службы prod, а на ПК выполняется `docker compose -p wallet-test ps`
- **THEN** все службы prod активны, а в `wallet-test` все сервисы running, и сервисы с healthcheck — healthy

#### Scenario: Старый prod не работает
- **WHEN** после переезда ПК перезагружен
- **THEN** ни один контейнер проекта `wallet-prod` не запущен

#### Scenario: Запуск без контура невозможен
- **WHEN** в каталоге wallet-infra выполняется `docker compose up -d` без настроек контура
- **THEN** compose завершается ошибкой о незаданной переменной контура и ни одного контейнера не создаёт

### Requirement: Адреса контуров
У каждого контура SHALL быть ровно одна точка входа для клиентов. У prod это `https://rpi1.tail5afb65.ts.net:8443`, доступный только в Tailscale, за которым стоит wallet-gateway. У test — wallet-gateway на порту 8091 ПК либо, если включён профиль `tls`, его TLS-прокси на порту 8444. Postgres test SHALL публиковаться только на `127.0.0.1:15432` ПК — для DBeaver/psql, Postgres prod SHALL слушать loopback Pi; клиентам из сети они SHALL NOT быть доступны. Остальные сервисы контура test, включая Redis, SHALL NOT публиковаться на порты хоста, кроме TLS-прокси при включённом профиле; прямой доступ к ним — только через `docker exec`.

#### Scenario: prod на адресе Pi
- **WHEN** клиент (браузер, Android) в Tailscale обращается к `https://rpi1.tail5afb65.ts.net:8443/healthz`
- **THEN** отвечает wallet-gateway на Pi

#### Scenario: prod на прежнем адресе
- **WHEN** клиент обращается к `http://<ПК>:8090/healthz`
- **THEN** соединение не устанавливается, старые данные не отдаются

#### Scenario: test на своём адресе
- **WHEN** выполняется `curl http://<хост>:8091/version`
- **THEN** отвечает wallet-gateway из `wallet-test`

#### Scenario: Контур с TLS
- **WHEN** в контуре включён профиль `tls` и выполняется `curl https://<хост>:8444/version` (test)
- **THEN** отвечает wallet-gateway из `wallet-test` через TLS-прокси

#### Scenario: БД доступна только с этой машины
- **WHEN** на хосте проверяются слушающие порты
- **THEN** Postgres test слушает только `127.0.0.1:15432`, порт Redis test не открыт, а Postgres и Redis prod на Pi не принимают соединений с телефона в Tailscale

#### Scenario: Вход в БД по паролю роли
- **WHEN** с этой машины выполняется подключение к `127.0.0.1:15432` ролью test с неверным паролем
- **THEN** Postgres отклоняет вход

### Requirement: Изоляция данных
У каждого контура SHALL быть свои Postgres и Redis: у prod на Pi, у test в своих томах и своей сети docker. Сервисы одного контура SHALL NOT иметь сетевого доступа к хранилищам и сервисам другого контура.

#### Scenario: Запись в test не видна в prod
- **WHEN** через `:8091` создаётся кошелёк
- **THEN** через адрес prod под тем же пользователем этого кошелька нет

#### Scenario: Межконтурный трафик невозможен
- **WHEN** из контейнера `wallet-test` выполняется обращение к базе или сервису проекта `wallet-satellite` либо к Postgres и Redis на Pi
- **THEN** соединение не устанавливается или отклоняется без доступа к данным

### Requirement: Изоляция секретов и токенов
У каждого контура SHALL быть свои пароли ролей Postgres и свой ключ подписи JWT google-auth. Токен, выданный одним контуром, SHALL NOT приниматься другим.

#### Scenario: Токен test не проходит в prod
- **WHEN** access-токен, полученный через `:8091`, отправляется в `GET https://rpi1.tail5afb65.ts.net:8443/api/wallets`
- **THEN** гейтвей prod отвечает 401

### Requirement: Отдельный Telegram-бот для test
В test SHALL работать отдельный Telegram-бот со своим токеном. Токен prod-бота @WalletTransaction_bot SHALL использоваться только в prod на Pi. У каждого бота ровно один работающий процесс.

#### Scenario: Два бота не конфликтуют
- **WHEN** оба контура запущены
- **THEN** ни один из ботов не получает от Telegram `409 Conflict` на getUpdates

#### Scenario: Токен prod-бота не попадает в test
- **WHEN** просматриваются переменные окружения контейнера wallet-telegram в `wallet-test`
- **THEN** в них токен test-бота, отличный от токена prod

### Requirement: LLM в контурах
wallet-ai prod SHALL работать на ПК и быть подключён к LM Studio на нём; при выключенном ПК ИИ в prod недоступен (см. `pc-satellite`). В test ИИ SHALL быть по умолчанию выключен: `/api/ai/status` отвечает `enabled=false`. Включается он только явной настройкой контура test.

#### Scenario: ИИ в test выключен по умолчанию
- **WHEN** выполняется `GET http://<хост>:8091/api/ai/status` с валидным токеном test
- **THEN** ответ содержит `enabled=false`

#### Scenario: ИИ в prod работает
- **WHEN** ПК включён, LM Studio запущен и выполняется `GET https://rpi1.tail5afb65.ts.net:8443/api/ai/status`
- **THEN** ответ содержит `enabled=true`

### Requirement: Приоритет prod при нехватке памяти
При нехватке памяти ПК процессы контура test SHALL завершаться раньше процессов спутника prod. У каждого сервиса SHALL быть потолок памяти.

#### Scenario: Приоритет задан
- **WHEN** просматривается `oom_score_adj` процессов контейнеров `wallet-satellite` и `wallet-test`, а на Pi — настройки служб prod
- **THEN** у всех процессов спутника значение ниже, чем у любого процесса test, а у каждого контейнера и каждой службы сервиса на Pi задан лимит памяти
