# DPIlamain

Watchdog для [nfqws2-keenetic](https://github.com/nfqws/nfqws2-keenetic) на роутерах Keenetic и Netcraze с Entware.

Проверяет, что запущен ровно один процесс `nfqws2` и действуют правила NFQUEUE. При сбое перезапускает сервис. Автообновление по умолчанию отключено.

## Установка одной командой

Если Entware и `nfqws2-keenetic` уже работают, подключитесь по SSH к **Entware** как `root` и вставьте команду. Нужны `wget` с HTTPS, BusyBox и 16 МиБ в `/tmp`.

```sh
(s=$(wget -O - https://raw.githubusercontent.com/georgehardcore/DPIlamain/a93caa36f904057c1bc8c4cba5946b22f7023156/install.sh) && [ -n "$s" ] && sh -c "$s")
```

[Установщик](install.sh) проверит SHA‑256 архива версии 1.0.0-4, установит недостающие зависимости через `opkg`, создаст резервную копию и запустит диагностику.

**Всё готово**, если видите `fail=0`, `running` и `health=ok`. Сохраните копию и файл `.sha256` на компьютере.

[Настройка с нуля](docs/INSTALL.md) · [Ручная установка](docs/INSTALL.md#6-установите-watchdog) ·
[Диагностика](docs/TROUBLESHOOTING.md) ·
[Восстановление](docs/RECOVERY.md) · [Безопасность](SECURITY.md) ·
[Последний релиз](https://github.com/georgehardcore/DPIlamain/releases/latest)

![DPIlamain — NFQUEUE watchdog](assets/dpilamain-cover-final.png)

![Бендер](assets/bender-hold-my-beer.png)
