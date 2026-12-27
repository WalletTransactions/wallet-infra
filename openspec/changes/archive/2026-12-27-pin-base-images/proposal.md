## Why
Чужие образы брались по тегу: тег `pgvector:pg16` в реестре уже указывал не на
тот образ, что работал на test. nginx 1.27 и Caddy 2.10.2 устарели (#150).

## What Changes
- Все чужие образы в compose-файлах и `migrate/migrate` — `образ:тег@sha256:…`.
- nginx 1.30.9, Caddy 2.11.9, свежий Redis 7. Postgres и OpenSearch — та же
  сборка, что работает сейчас: выкат не пересоздаёт базы.
- Обновления предлагает Dependabot; мажорные версии — только вручную.

## Не входит
Подпись своих артефактов (cosign). Цепочка rc → test → prod уже привязана к
digest, ревизия артефакта ARMv6 сверяется с проверенным образом. Проверка
подписи добавила бы выкату prod зависимость от внешнего сервиса.

## Capabilities
### Modified Capabilities
- `deployment-environments`: откуда берутся чужие образы.

## Impact
Выкат на test пересоздаёт tls-proxy и redis. Спутник prod получит nginx со
следующим выкатом wallet-infra в prod.
