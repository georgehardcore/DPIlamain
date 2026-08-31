# DPIlamain: оформление GitHub

## Repository description

```text
DPIlamain: structural watchdog, recovery and backup for nfqws2-keenetic on Keenetic/Netcraze + Entware; AUTO_UPGRADE is off by default.
```

## Topics

```text
keenetic
netcraze
entware
nfqws
nfqws2
nfqueue
anti-dpi
youtube
android-tv
google-tv
smart-tv
guest-wifi
watchdog
router
opkg
```

## Имя первого релиза

```text
v1.0.0-4 — DPIlamain: nfqws2 watchdog + recovery kit
```

## Короткое описание релиза

```text
Первый публичный релиз DPIlamain для nfqws2-keenetic на Keenetic/Netcraze с
Entware. Проверяет pidfile/process/NFQUEUE и перезапускает сервис.
AUTO_UPGRADE=0 по умолчанию; после явного включения и трёх сбоев выполняется
dry-run цели с точным именем nfqws2-keenetic. В комплекте doctor, bounded
snapshot/restore, rollback, инсталлятор зависимостей и русская документация.
Restore транзакционно нормализует `/opt/etc/nfqws2` в `root:root 0755`, а при
rollback возвращает его точные прежние metadata последними; doctor сообщает об
этом каталоге отдельным кодом E216.

Перед установкой проверьте SHA256SUMS.txt. Сначала рекомендуется открыть
docs/INSTALL.md. Точное имя пакета не подтверждает provenance: opkg разрешает
feeds глобально, а maintainer scripts запускаются от root. Это не VPN и не
стратегия для конкретного провайдера.
```

## Проверено перед первым релизом

- Keenetic Giga KN-1011 + Entware;
- install → doctor → snapshot/verify/restore;
- плановый reboot и autostart;
- uninstall только watchdog с сохранением upstream-сервисов → clean reinstall;
- итоговый doctor: 39 OK / 0 WARN / 0 FAIL;
- HTTPS: Google connectivity и YouTube — 204, `example.com` — 200.

Это не VPN, проект не меняет внешний IP, а `AUTO_UPGRADE=0` остаётся значением
по умолчанию. До появления подписанного тега authenticity исходников и
артефактов опирается на GitHub-аккаунт владельца, HTTPS и отдельно проверенный
`SHA256SUMS.txt`; checksum сам по себе не является подписью.

## Assets релиза

- `nfqws2-watchdog_1.0.0-4_all.ipk`
- `nfqws2-recovery-kit-1.0.0-4.tar.gz`
- `SHA256SUMS.txt`

## Чеклист публикации

- [ ] После создания репозитория добавить в `CHANGELOG.md` release/compare links.
- [ ] Прогнать GitHub Actions.
- [ ] Проверить release SHA-256 локально.
- [ ] Убедиться, что опубликованы ровно два артефакта и точный `SHA256SUMS.txt`.
- [ ] Выполнить две последовательные сборки и убедиться, что IPK, recovery-kit и
      `SHA256SUMS.txt` совпадают байт-в-байт.
- [ ] Убедиться, что в git нет `snapshots/`, router backup, ключей и endpoints.
- [ ] Установить release asset на тестовый Keenetic/Netcraze.
- [ ] Проверить start после плановой перезагрузки.
- [ ] Включить Private vulnerability reporting и проверить приватную форму:
      https://github.com/georgehardcore/DPIlamain/security/advisories/new

## Поисковые формулировки, уже покрытые README/FAQ

- YouTube не работает на Keenetic / Netcraze.
- nfqws2 Keenetic автоматическое обновление.
- Entware watchdog для nfqws / NFQUEUE.
- отдельный Wi‑Fi для ТВ / Google TV / Android TV.
- Guest Wi-Fi anti-DPI / обход DPI без VPN.
- backup и восстановление nfqws2 после переустановки Entware.

Не добавляйте невидимый keyword stuffing: реальные формулировки уже находятся в
заголовках и FAQ, поэтому индексируются нормально и не выглядят как спам.

DPIlamain не аффилирован с `nfqws2-keenetic`, Entware, Keenetic или Netcraze;
названия и товарные знаки принадлежат их владельцам.
