# Contributing

Спасибо за тестирование на Keenetic и Netcraze.

## Перед Pull Request

```sh
sh -n src/opt/sbin/nfqws2-watchdog
sh -n src/opt/sbin/nfqws2-recovery
sh -n src/opt/sbin/nfqws2-doctor
sh tests/run.sh
```

На Windows соберите release:

```powershell
./build.ps1
./tests/verify-package.ps1
```

## Инварианты проекта

- POSIX/BusyBox `sh`, без bash-only конструкций.
- Никакого общего `opkg upgrade`.
- Никаких команд изменения KeeneticOS/NetcrazeOS policy из watchdog.
- Никаких reboot/reset/format/delete-backups.
- Новая зависимость требует doctor-check, документации и теста.
- Recovery обязан отвергать неизвестные members/schema/scope.
- Логи не должны содержать IP/MAC, ключи, пароли или endpoints.

Не добавляйте в commit `build/`, `dist/`, snapshots, приватные ключи,
пользовательские конфиги и `assets/references/`. Issue и PR не должны включать
пользовательские snapshots или полный router config.

Участвуя в проекте, вы соглашаетесь с [Code of Conduct](CODE_OF_CONDUCT.md).
Уязвимости сообщайте по правилам [Security Policy](SECURITY.md), а не через
публичный Issue. Отправленные изменения распространяются по лицензии
[MIT](LICENSE) проекта.
