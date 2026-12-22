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
| `bash infra/rpi/install-web.sh` | статика wallet-web и nginx |
| `bash infra/rpi/setup-pc-link.sh` | wallet-ai и wallet-docs с ПК и служебный вход на Pi только для ПК |
| `bash infra/rpi/setup-redis.sh` | сохранять сессии в Redis на карту (AOF) |
| `bash infra/rpi/setup-backup.sh` | суточный дамп баз на самой Pi |
| `bash infra/env/pi-backup-pull.sh` | забрать новые дампы с Pi на ПК; раз в час это делает job Jenkins `rpi-backup` |
| `bash infra/rpi/restore-check.sh [каталог]` | развернуть дамп во временной базе, посчитать таблицы и операции |
| `bash infra/rpi/restore.sh <каталог>` | восстановить базы на Pi (без `--confirm` ничего не меняет) |

Переменные `PI` и `PI_KEY` меняют адрес и ключ SSH.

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

Чату и разбору трат нужна модель в LM Studio: `bash wallet-ai/scripts/lms-load.sh`.
