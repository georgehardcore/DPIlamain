# Changelog

Формат основан на [Keep a Changelog](https://keepachangelog.com/ru/1.1.0/).
Версия пакета использует схему `MAJOR.MINOR.PATCH-RELEASE`.

## [Unreleased]

### Planned

- Проверка на дополнительных моделях Keenetic и Netcraze.
- Опциональная публикация пакета в отдельном Entware feed после полевых тестов.

## [1.0.0-4] — 2026-08-31

### Fixed

- Restore до первой записи транзакционно сохраняет существование и точные
  owner/mode каталога `/opt/etc/nfqws2`, затем нормализует его в
  `root:root 0755` перед атомарной заменой конфигурации. Это устраняет полевой
  отказ на upstream-каталоге с некорневыми owner metadata.
- Rollback держит каталоги конфигурации и списков root-controlled до возврата
  всех дочерних файлов, после чего восстанавливает прежние metadata каталога
  `/opt/etc/nfqws2` строго последними.
- Parent gating по-прежнему fail-closed отклоняет symlink, не-каталог,
  небезопасного владельца или group/world-writable parent; состояние
  изначально отсутствующего каталога проверяется и возвращается без слепого
  удаления непустого пути.
- `nfqws2-doctor full` получил `E216`: отсутствующий, подменённый или
  не являющийся каталогом `/opt/etc/nfqws2` — ошибка, а обычное отклонение от
  `root:root 0755` — предупреждение до успешного trusted restore.
- Release-сборка фиксирует порядок и mtime tar members; две последовательные
  сборки дают побайтово одинаковые IPK, recovery-kit и checksum manifest.
- Публичные README и recovery-kit используют оригинальную нейтральную обложку;
  README также содержит отдельную неофициальную fan-art пасхалку с Бендером,
  которая не включается в IPK или recovery-kit. Остальные черновики и reference-
  изображения исключены из Git и release assets.

### Verified

- Полевой lifecycle smoke на Keenetic Giga KN-1011 + Entware: install,
  `doctor`, snapshot/verify/restore, плановый reboot/autostart и
  uninstall/reinstall того же проверенного IPK.
- После чистой переустановки: `doctor` — 39 OK / 0 WARN / 0 FAIL, один процесс
  `nfqws2`, один `ss-local`, девять NFQUEUE-правил, watchdog `health=ok`.
- HTTPS-пробы с клиента: Google connectivity и YouTube — HTTP 204,
  `example.com` — HTTP 200.
- Версии `1.0.0-1`–`1.0.0-3` были только локальными smoke-кандидатами и публично
  не выпускались.

## 1.0.0-3 — 2026-08-31

### Fixed

- Init сохраняет строгую проверку трёх argv-полей watchdog, но принимает оба
  доверенных пути shell: firmware `/bin/sh` и фактический Entware
  `/opt/bin/sh`. Полевой lifecycle smoke на KN-1011 обнаружил, что BusyBox
  запускает daemon со вторым вариантом; прежняя проверка видела занятый lock,
  но не признавала его владельца и оставляла пакет в состоянии `unpacked`.
- Новый release number заставляет `opkg` заменить все файлы не опубликованного
  smoke-кандидата `1.0.0-2`, вместо сообщения `up to date` с повторным запуском
  старого `postinst`.

## 1.0.0-2 — 2026-08-31

### Fixed

- Метаданные файлов и каталогов больше не зависят от GNU-only `stat -c`:
  Keenetic Entware с BusyBox 1.37 использует проверенный terse-формат `stat -t`,
  а ограниченный fallback `LC_ALL=C ls -ldn` точно декодирует owner/mode,
  включая setuid, setgid и sticky bits. Daemon lock сравнивается по тем же
  device/inode из `stat -t` и по-прежнему fail-closed при неоднозначном выводе.
- Recovery больше не резервирует сумму максимальных размеров members, tar и
  gzip для маленького локального snapshot: место проверяется по фактическим
  данным на каждой фазе, поэтому конфиг порядка 56 КиБ помещается при примерно
  10 МиБ свободного `/opt` и сохранённом защитном остатке 8 МиБ.
- Init больше не зависит от отсутствующего в минимальной Entware сборке `nohup`:
  background-child игнорирует HUP до `exec`, а daemon затем устанавливает свои
  lifecycle traps.
- Recovery вызывает все пять используемых форм `tar` только как
  `/opt/bin/busybox tar`, поэтому несовместимый `/opt/usr/bin/tar` раньше в PATH
  не влияет на snapshot/verify/restore.
- Сравнение конфига до и после targeted upgrade использует валидированный
  64-hex вывод `/opt/bin/busybox sha256sum`; отсутствующий `cksum` не требуется.
- Recovery и watchdog в production `/opt` fail-closed не переходят к host
  applet'ам, если `/opt/bin/busybox` отсутствует или не исполняется; fallback
  сохранён только для изолированных developer-prefix тестов.
- Backup перед targeted upgrade копирует bounded config/list только через
  `/opt/bin/busybox dd`; недоступный SHA-256 останавливает цикл до `opkg update`,
  а недоступный `dd` — до package install.

### Safety

- Лимиты архива, tar, отдельных файлов и их суммы не ослаблены. Запись каждого
  gzip/tar/member stream дополнительно ограничивается текущим местом выше
  защитного остатка; слишком большой или сильно сжимаемый вход отклоняется и не
  оставляет publishable partial snapshot.
- Restore применяет тот же поэтапный расчёт для frozen input, prepared staging,
  rollback-state и обязательного pre-restore snapshot, сохраняя rollback до
  первой замены файла.
- Recovery-kit содержит текущий `recovery.sh` и использует его для pre-install
  snapshot, поэтому старый установленный recovery не блокирует low-space upgrade
  до распаковки исправленного `.ipk`.
- Doctor выдаёт явный `E110` и блокирует pre-install snapshot/local package
  mutation, если точные операции BusyBox `stat -t/-Lt`, `tar`, `gzip`, `dd`,
  `mkfifo` или `sha256sum` не проходят. Probe сравнивает device/inode lock
  pathname и открытого `/proc/.../fd/...`; отсутствующие `nohup`/`cksum` не
  требуются.
- Release-kit проверяется и распаковывается квалифицированным BusyBox в приватном
  каталоге `/tmp` после проверки минимум 16 МиБ свободного временного/RAM-места,
  не расходуя малый защищаемый остаток `/opt`; `STOP` короткозамыкает цепочку до
  создания `STAGE`.

## 1.0.0-1 — 2026-08-31

### Added

- POSIX/BusyBox watchdog с интервалом проверки 5 минут.
- Структурная проверка pidfile/PID/идентичности процесса, точного количества
  процессов и NFQUEUE-правил без доверия к exit-коду upstream init-status.
- Restart recovery с cooldown 15 минут.
- Безопасное восстановление после crash со stale pidfile: два чистых process-
  discovery, повторная проверка неизменности pidfile и отказ при любом конфликте.
- Три подтверждённых сбоя до попытки обновления.
- `opkg --noaction` перед точечным `opkg upgrade nfqws2-keenetic`.
- Суточный cooldown обновлений и проверка свободного места.
- Backup официальных conffiles перед обновлением.
- `nfqws2-doctor` с режимами `deps`, `preflight`, `full` и текущей картой кодов:
  E109 для недостоверного запроса базы `opkg`, E209/E210 для приватных metadata,
  E212 для `AUTO_UPGRADE`, E213–E215 для owner/mode списков, E304/E305 для
  операционных сбоев `pidof`/`iptables-save` и E403 для unknown daemon state.
- Recovery snapshot с whitelist, schema/scope validation и обязательным adjacent
  `.sha256`; старые/внешние архивы без sidecar получают `checksum=absent` и только
  bounded структурную проверку.
- Восстановление через фиксированный staging без распаковки путей из tar.
- Атомарная замена файлов, pre-restore backup и rollback при ошибке.
- Повторная проверка типа цели непосредственно перед атомарной заменой: restore
  fail-closed отклоняет подмену файла на каталог или symlink-to-directory и не
  позволяет portable `mv` ложно сообщить об успешной установке.
- Root restore также отклоняет group/world-writable parent, проверяет lock-file
  metadata без ignore и не передаёт recovery-lock descriptors tar/gzip-потомкам.
- Daemon-status подтверждает не только owner/PID/fd inode, но и занятость flock;
  watchdog стартует из `/`, не удерживая каталог вызывающего пользователя.
- Приватный recovery work-root `root:root 0700` для frozen input, staging и
  rollback-state с сохранением только при фатальной recovery-ошибке.
- Нормализация restore metadata: static lists `root:<service> 0440`, `auto.list`
  `<service>:<service> 0600`; обычный drift отражается E213–E215 как warning.
- Entware `.ipk`, переносимый recovery-kit и repeatable Windows release-процесс;
  timestamps/метаданные recovery-kit не обещают bit-for-bit reproducibility.
- Инсталлятор `--fix-deps` с явной диагностикой зависимостей.
- Документация для Keenetic, Netcraze, ТВ/Google TV/Android TV и Guest Wi‑Fi.
- Локальные тесты здорового состояния, restart, targeted update и recovery.
- `nfqws2-watchdog(8)` и read-only пасхалка `force`.

### Safety

- Домашняя сеть, DNS, Wi‑Fi, политики KeeneticOS/NetcrazeOS и VPN не меняются.
- Нет общего `opkg upgrade`, reboot, автоматического форматирования или удаления backup.
- `AUTO_UPGRADE=0` по умолчанию. При явном `1` `opkg update` обновляет все feeds,
  resolver работает глобально, а exact package name задаёт scope, но не provenance.
- Snapshot checksum относится к integrity, а не authentication: sidecar не
  является подписью и защищает от подмены лишь при отдельно доверенном hash.
- Snapshot ограничен конфигом/списками nfqws2 и watchdog, но сами доменные/IP-
  списки и custom-параметры считаются чувствительными и не предназначены для Issue.

[Unreleased]: https://github.com/georgehardcore/DPIlamain/compare/v1.0.0-4...HEAD
[1.0.0-4]: https://github.com/georgehardcore/DPIlamain/releases/tag/v1.0.0-4
