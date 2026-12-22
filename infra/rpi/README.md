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
| `bash infra/rpi/backup.sh` | разовый дамп на ПК |
| `bash infra/rpi/restore-check.sh <каталог>` | развернуть дамп во временной базе и посчитать таблицы |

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

Копия на той же карте не спасает от смерти карты.
