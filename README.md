# DPIlamain

Watchdog для [nfqws2-keenetic](https://github.com/nfqws/nfqws2-keenetic) на роутерах Keenetic и Netcraze с Entware.

Проверяет, что запущен ровно один процесс `nfqws2` и действуют правила NFQUEUE. При сбое перезапускает сервис. Автообновление по умолчанию отключено.

## Как настроить

- **Первый раз?** [Начните с резервной копии и настройки роутера](docs/INSTALL.md#1-сначала-сохраните-конфигурацию-роутера).
- **Entware и nfqws2 уже работают?** [Установите DPIlamain](docs/INSTALL.md#6-установите-watchdog) в терминале Entware.

[Проверьте результат](docs/INSTALL.md#7-проверьте-результат). Если видите `fail=0`, `running` и `health=ok`, всё готово.

[Диагностика](docs/TROUBLESHOOTING.md) ·
[Восстановление](docs/RECOVERY.md) · [Безопасность](SECURITY.md) ·
[Последний релиз](https://github.com/georgehardcore/DPIlamain/releases/latest)

![DPIlamain — NFQUEUE watchdog](assets/dpilamain-cover-final.png)

![Бендер](assets/bender-hold-my-beer.png)
