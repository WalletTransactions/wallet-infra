## Why
Ключ выката, лежащий у Jenkins, давал на Pi любую команду под root (#145).

## What Changes
- На Pi — диспетчер `/usr/local/sbin/wallet-deploy` с фиксированным набором
  команд; ключ Jenkins ограничен им через forced command.
- Юниты systemd и конфиг nginx ставит владелец своим ключом
  (`setup-deploy-verbs.sh`); присланные выкатом только сверяются.
- `install.sh`, `install-web.sh`, `rollback.sh`, `deploy-pi.sh`, `test-refresh.sh`
  ходят через диспетчер.

## Не входит
- docker.sock у Jenkins: он сам собирает и запускает контейнеры, узкий прокси
  пришлось бы открыть почти полностью. Остаётся принятым риском.
- Личный ключ владельца на ПК: root на ПК прочитает и его. Помогает только
  пароль на ключе.

## Capabilities
### Modified Capabilities
- `prod-on-pi`: что может ключ выката.

## Impact
**Порядок:** сначала `setup-deploy-verbs.sh`, затем выкат wallet-infra в prod,
`setup-deploy-key.sh` и только потом выкат сервиса: с неограниченным ключом команды
`wallet-deploy` попадают в обычную оболочку. До этого выкат в prod и `test-refresh`
останавливаются с ошибкой, prod не меняется.
