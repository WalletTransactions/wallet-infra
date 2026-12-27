## ADDED Requirements

### Requirement: Пароль Redis
Redis на Pi SHALL отвечать только после аутентификации. Пароль SHALL NOT попадать в
аргументы команд и журнал.

#### Scenario: Локальный процесс без пароля
- **WHEN** процесс на Pi обращается к Redis без пароля
- **THEN** он получает `NOAUTH`

### Requirement: Фаервол Pi
Pi SHALL принимать новые соединения только через Tailscale, а Postgres — только с
адреса ПК. Правила SHALL включаться при загрузке.

#### Scenario: SSH из домашней сети
- **WHEN** устройство открывает порт 22 по адресу Pi в LAN
- **THEN** соединение не устанавливается, через Tailscale SSH работает

### Requirement: Автоматические обновления
Pi SHALL ежедневно сама ставить обновления Raspbian и Raspberry Pi
Foundation (openssl, libc) и SHALL NOT сама перезагружаться,
обновлять ядро, прошивку, NetworkManager и Tailscale.

#### Scenario: Источника нет
- **WHEN** скрипт настройки не находит один из источников
- **THEN** он завершается с ошибкой, а не сообщает об успехе
