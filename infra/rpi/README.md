# infra/rpi — prod на Raspberry Pi 1 B

Скрипты запускаются на ПК и ходят на Pi по SSH. Docker на Pi нет: сервисы — службы
systemd, вход один — `tailscale serve` (:8443) → wallet-gateway. План переезда prod
с ПК — `openspec/changes/move-prod-to-pi`.

На диске NTFS бит исполнения не хранится, поэтому запускайте через `bash`.

| Команда | Что делает |
|---|---|
| `bash infra/rpi/make-env.sh` | env-файлы сервисов в `~/.config/wallet-secrets/rpi/` со своим ботом и ключом JWT |
| `bash infra/rpi/make-env.sh --prod` | то же с ботом и ключом prod; только когда `wallet-prod` на ПК остановлен |
| `bash infra/rpi/install.sh <сервис> <версия>` | артефакт из ghcr → миграции → бинарник → проверка; не поднялся — возврат прежнего |
| `bash infra/rpi/rollback.sh <сервис>` | вернуть предыдущий бинарник (схема базы не откатывается) |
| `bash infra/rpi/install-web.sh [версия]` | статика wallet-web и nginx: из образа ghcr, без версии — из рабочей папки |
| `bash infra/rpi/setup-pc-link.sh` | wallet-ai и wallet-docs с ПК и служебный вход на Pi только для ПК |
| `bash infra/rpi/setup-metrics.sh` | node-exporter: CPU, память и сеть платы для Grafana на ПК; после него — `setup-pc-link.sh` |
| `bash infra/rpi/setup-replication.sh` | живая копия базы wallet для ПК: репликация, роль `replicator`, вход только с ПК; первый запуск перезапускает Postgres |
| `bash infra/rpi/setup-redis.sh` | сохранять сессии в Redis на карту (AOF) |
| `bash infra/rpi/setup-firewall.sh` | nftables input-фильтр: пускать только loopback/established/tailscale0/ICMP/DHCP, закрыть LAN; авто-откат через `$TIMEOUT`c без подтверждения (wallet-infra#146) |
| `bash infra/rpi/setup-unattended-upgrades.sh` | авто-установка обновлений Raspbian и Raspberry Pi Foundation (openssl, libc) без авто-ребута; ядро, прошивка, NetworkManager и tailscale — вручную (wallet-infra#146) |
| `bash infra/rpi/setup-backup.sh` | суточный дамп баз на самой Pi |
| `bash infra/env/pi-backup-pull.sh` | забрать новые дампы с Pi на ПК; раз в час это делает job Jenkins `rpi-backup` |
| `bash infra/rpi/restore-check.sh [каталог]` | развернуть дамп во временной базе, посчитать таблицы и операции |
| `bash infra/rpi/restore.sh <каталог>` | восстановить базы на Pi (без `--confirm` ничего не меняет) |

Переменные `PI` и `PI_KEY` меняют адрес и ключ SSH.

**Права ключа выката (#145).** Jenkins выкатывает через `wallet-deploy` на Pi — это
фиксированный набор команд. Диспетчер, юниты и конфиг nginx ставит владелец:
`setup-deploy-verbs.sh`; повторять, когда меняются `infra/rpi/{deploy,systemd,nginx}`.
Затем `setup-deploy-key.sh` ограничивает ключ — до первого выката сервиса: с
неограниченным ключом команду `ping` выполнит оболочка Pi, и выкат остановится.
Проверка без Pi: `test-deploy-verbs.sh`.

## Сборка

Бинарники под ARMv6 собирает GitHub Actions по тегу сервиса
(`.github/workflows/service-armv6.yml`) и публикует пакетами
`ghcr.io/wallettransactions/<сервис>-armv6`. Образ сборщика — `rpi-builder`
(`.github/workflows/rpi-builder.yml`, `infra/rpi/builder`).

## Бэкап

Служба `wallet-backup` каждую ночь в 03:30 кладёт дампы auth, wallet и telegram в
`/var/backups/wallet/<время>/` и хранит 7 последних. Если Pi была выключена, дамп
снимется после включения.

```
ssh ivan@rpi1.tail5afb65.ts.net 'systemctl status wallet-backup; ls /var/backups/wallet'
```

Копия на той же карте не спасает от смерти карты, поэтому включённый ПК раз в час
забирает новые дампы в `/run/media/ivan/DATA/wallet-backups/rpi/<время>/` и хранит их
14 суток (7 последних — всегда). Ключ для этого, `~/.config/wallet-secrets/rpi/backup/`,
умеет на Pi только показать список дампов и прочитать дамп.

Нужен дамп прямо сейчас:

```
ssh ivan@rpi1.tail5afb65.ts.net 'sudo systemctl start wallet-backup'
bash infra/env/pi-backup-pull.sh
```

## Восстановление

**Восстановление откатывает и телефоны.** Телефон увидит, что он новее сервера,
перечитает всё заново и удалит у себя уже отправленные операции новее дампа. Останутся
только те, что ещё не отправлены. Телефон — не запасная копия.

1. Выберите копию и проверьте её, prod это не затрагивает:
   ```
   ls /run/media/ivan/DATA/wallet-backups/rpi
   bash infra/rpi/restore-check.sh /run/media/ivan/DATA/wallet-backups/rpi/<время>
   ```
2. Посмотрите, что будет сделано, затем подтвердите временем той же копии:
   ```
   bash infra/rpi/restore.sh /run/media/ivan/DATA/wallet-backups/rpi/<время>
   bash infra/rpi/restore.sh /run/media/ivan/DATA/wallet-backups/rpi/<время> --confirm <время>
   ```
   Сначала дамп разворачивается рядом. Потом сервисы останавливаются, снимается дамп
   текущего состояния, и базы меняются местами.
3. Передумали — восстановите дамп, снятый на шаге 2: он самый новый на Pi, на ПК его
   заберёт `pi-backup-pull.sh`. Прежние базы лежат в Postgres на Pi как
   `<база>_before_restore` до следующего восстановления.

Сессии в Redis не меняются, входить заново не нужно.

## Логи

Сервисы пишут в журнал Pi. Он живёт в памяти, до 32 МБ: карта не изнашивается, но
перезагрузка его стирает. В спокойный день этого хватает на пару суток, частые выкаты и
входы по SSH вытесняют старое быстрее.

Пока на ПК поднят стек логов (`docker compose -f infra/logging/compose.yaml up -d`),
контейнер `pi-journal` забирает журнал в OpenSearch: сначала пропущенное, дальше вживую.
Стек выключен — записи ждут на Pi, вытесненное новыми пропадает. В Dashboards это
`env: prod` и `host: pi`.

```bash
bash infra/rpi/setup-logs.sh                                    # ключ и размер журнала, один раз
docker compose -f infra/logging/compose.yaml logs pi-journal    # подключился ли
ssh ivan@<pi> 'journalctl -u "wallet-*" -f -o cat'              # вживую без стека
```

## Переезд prod с ПК

```bash
bash infra/rpi/move-prod.sh rehearse                  # старый prod работает дальше
bash infra/rpi/move-prod.sh final --confirm ПЕРЕЕЗД   # простой около 6 минут
bash infra/rpi/move-prod.sh abort --confirm ОТКАТ     # вернуть старый prod
```

Скрипт снимает дамп, разворачивает его на Pi рядом с рабочими базами и сверяет отпечаток
(`fingerprint.sql`: строки всех таблиц, головы `change_stream`, хеш операций). Не сошлось —
базы не подменяются. Сессии Redis переносятся, входить заново не нужно. Дампы лежат в
`wallet-backups/move/` и сами не удаляются.

До `final` оба телефона синхронизируются со старым адресом, автосинк на них выключается.
`abort` годится, только пока на Pi никто ничего не записал.

## Спутник на ПК

wallet-ai и wallet-docs контура prod работают на ПК отдельным проектом
`wallet-satellite` (`compose.satellite.yaml`). ПК выключен — prod работает без ИИ и
справки, запросы к ним получают 502.

```
bash infra/satellite/install-service.sh        # автозапуск при включении ПК
bash infra/satellite/up.sh                     # поднять или обновить
bash infra/satellite/up.sh compose ps          # docker compose спутника
bash infra/env/docs-index.sh satellite all     # залить индекс справки
```

Чату и разбору трат нужна модель в LM Studio. Её после входа в систему загружает служба
`wallet-lms`, она занимает почти всю видеопамять (8 ГБ). Освободить её до следующего входа:
`lms unload wallet-parse`, вернуть: `systemctl --user restart wallet-lms`. Отключить
автозапуск: `bash infra/satellite/install-service.sh --no-lms`.

## Отчёты и MCP на ПК

Включённый ПК считает отчёты prod по живой копии базы, выключенный — их считает Pi. Запись,
вход и синхронизация всегда на Pi. Выбирает nginx на Pi (`127.0.0.1:8094`, туда ходят gateway,
wallet-mcp, wallet-telegram и wallet-ai): сначала гейт на ПК (`:18084`), а при отказе или
молчании дольше 5 с — локальный wallet-report. Кто посчитал, видно в заголовке
`X-Report-Source: pc|pi` ответа `:8094`.

```
bash infra/rpi/setup-replication.sh          # Pi: источник копии
bash infra/rpi/setup-pc-link.sh              # Pi: nginx
bash infra/satellite/up.sh                   # ПК: wallet-report и гейт
bash infra/satellite/replica.sh              # ПК: создать копию заново, около 2 минут
bash infra/satellite/install-service.sh      # ПК: службы, в том числе wallet-report-accel
```

Служба `wallet-report-accel` раз в 5 с сверяет копию с Pi и открывает гейт, только когда копия
догнала Pi, а схема базы и версия wallet-report те же. Копию, которая не может догнать, она
создаёт заново сама; эти случаи проверяет `bash infra/satellite/replica-test.sh` на временной паре
баз. На время выката wallet-api и wallet-report отчёты считает Pi. Состояние: `systemctl --user status wallet-report-accel`.

**Выключить ускорение:** `touch ~/.local/state/wallet-envs/prod/report-accel.off`, через 10 с все
отчёты считает Pi. Включить: удалить файл.

**Убрать совсем:** выключить, затем `bash infra/rpi/setup-replication.sh --off`. Иначе Pi хранит
для копии журнал изменений, но не больше 1 ГБ: дальше копия создаётся заново.
