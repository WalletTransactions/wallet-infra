# Spec Delta

## MODIFIED Requirements

### Requirement: Один стек наблюдаемости на оба контура
Логи и метрики контура test и спутника prod на ПК SHALL собираться одним стеком логов (OpenSearch, Fluent Bit) и одним стеком метрик (Prometheus, Grafana). Логи и метрики служб prod на Pi в этот стек SHALL NOT собираться: они доступны на самой Pi. Отдельный стек на контур SHALL NOT заводиться.

#### Scenario: Оба контура в одном стеке
- **WHEN** test, спутник и стеки логов и метрик запущены
- **THEN** в OpenSearch есть записи логов test и спутника, а в Prometheus их цели в состоянии up

#### Scenario: Логи prod на Pi
- **WHEN** нужно посмотреть лог wallet-api в prod
- **THEN** он читается через `journalctl` на Pi, а в Prometheus нет постоянно неисправных целей остановленного `wallet-prod`

### Requirement: Логи помечены контуром
Каждая запись лога сервиса контура SHALL содержать поле `env` со значением `prod` или `test`. Значение SHALL выводиться из имени compose-проекта контейнера; записи `wallet-satellite` получают `prod`.

#### Scenario: Фильтр по контуру
- **WHEN** в OpenSearch выполняется поиск по `env:test`
- **THEN** находятся только записи контейнеров проекта `wallet-test`

### Requirement: Метрики помечены контуром
Каждая собираемая метрика сервисов и хранилищ контура SHALL иметь метку `env` со значением `prod` или `test`. Экспортёры Postgres и Redis SHALL быть у test свои; для prod на Pi их нет.

#### Scenario: Один сервис в двух контурах
- **WHEN** в Prometheus выполняется запрос `up{job="wallet-ai"}`
- **THEN** возвращаются две серии, с `env="prod"` и `env="test"`

#### Scenario: Дашборд по контуру
- **WHEN** в дашборде Grafana выбирается переменная `env=test`
- **THEN** панели показывают только метрики контура test

### Requirement: Стек наблюдаемости не связывает контуры
Подключение стека метрик к сетям обоих контуров SHALL NOT открывать сетевой путь между контурами.

#### Scenario: Нет пути через Prometheus
- **WHEN** из контейнера `wallet-test` выполняется обращение к сервису `wallet-satellite`
- **THEN** соединение не устанавливается, несмотря на то что Prometheus подключён к обеим сетям
