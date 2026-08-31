# DPIlamain: восстановление после сбоя или переустановки Entware

## Что recovery-kit может восстановить

- watchdog и его init-скрипт;
- `nfqws2.conf`;
- пять официальных list-файлов;
- настройки watchdog.

Он не восстанавливает Entware, компоненты прошивки, Wi‑Fi, пароли, политику
доступа и полный конфиг роутера.

## Обычный сбой сервиса

Сначала не восстанавливайте файлы:

```sh
/opt/sbin/nfqws2-doctor full
/opt/sbin/nfqws2-watchdog once
```

Restore нужен, если конфиг удалён/повреждён или Entware переустановлен.

## Entware переустановлен, прошивка роутера не сбрасывалась

1. Установите и смонтируйте Entware в `/opt` на поддерживаемом Keenetic/Netcraze.
2. Установите firmware Netfilter modules, если компонент исчез.
3. Настройте выбранный доверенный feed и установите upstream `nfqws2-keenetic`.
4. Распакуйте recovery-kit и запустите `./install.sh`.
5. Перенесите сохранённый snapshot на роутер.
6. Проверьте его без записи:

   ```sh
   /opt/sbin/nfqws2-recovery verify /absolute/path/snapshot.tar.gz
   ```

   Если рядом есть `<snapshot>.sha256`, утилита сначала сверяет checksum
   замороженной входной копии и только затем начинает gzip/tar-обработку. Snapshot,
   созданный текущей версией DPIlamain, всегда должен иметь такой sidecar.

   Старые или внешние архивы без sidecar не отклоняются автоматически: они
   проходят bounded структурную проверку с явным `checksum=absent`. Ожидаемая
   строка также содержит `content-trust=unchecked`: проверка подтверждает форму,
   но не автора. Checksum защищает от повреждения/подмены лишь тогда, когда
   ожидаемое значение получено отдельно по доверенному каналу; sidecar рядом с
   архивом не является подписью. Продолжайте только со своим snapshot из
   доверенного хранилища — `nfqws2.conf` является shell-конфигурацией upstream.

7. Восстановите:

   ```sh
   /opt/sbin/nfqws2-recovery restore /absolute/path/snapshot.tar.gz --yes
   ```

8. Запустите doctor:

   ```sh
   /opt/sbin/nfqws2-doctor full
   ```

После успешного restore каталог `/opt/etc/nfqws2` получает `root:root 0755`, а
конфиги — `root:root 0600`. Статические списки
`user.list`, `exclude.list`, `ipset.list`, `ipset_exclude.list` получают
`root:<service> 0440`, а изменяемый процессом `auto.list` —
`<service>:<service> 0600`; service UID/GID определяется из восстановленного
upstream-конфига.

Политика KeeneticOS/NetcrazeOS обычно остаётся в прошивке, но проверьте её по
`ROUTER-POLICY.md`.

## Был factory reset

После factory reset сначала вручную восстановите безопасную штатную резервную
копию роутера либо заново создайте сегмент и политику `NFQWS`. Не загружайте в
GitHub полный backup прошивки.

Затем выполните сценарий переустановки Entware выше. Наш snapshot не заменяет
штатный backup роутера — это намеренное ограничение приватности.

## Restore завершился ошибкой

Утилита сначала замораживает и проверяет вход, затем останавливает watchdog,
фиксирует точное состояние nfqws2 и останавливает его. До первой записи она
сохраняет unpacked rollback и отдельный portable pre-restore backup. Rollback-
state включает существование и точные owner/mode `/opt/etc/nfqws2`. Перед
атомарной заменой разрешённых файлов этот каталог приводится к `root:root 0755`;
symlink, не-каталог или небезопасный parent отклоняются fail-closed. При обычной
ошибке или перехватываемом `SIGHUP`, `SIGINT`, `SIGTERM` exit-trap пытается
вернуть старые дочерние файлы, затем metadata каталогов в порядке изнутри наружу
(точные metadata `/opt/etc/nfqws2` — последними), и состояние служб. Сам
rollback также может завершиться ошибкой; это best-effort recovery, а не
обещание durability.

`SIGKILL`, потеря питания и внезапное исчезновение накопителя не перехватываются.
Per-file rename атомарен, но multi-file restore не имеет persistent transaction
journal и не выполняет `fsync`-barriers для всего набора файлов/каталогов. Поэтому
после crash возможны mixed old/new files, неполные metadata и остановленные либо
частично восстановленные службы. Сообщение `restore=ok` до аварии не является
гарантией сохранения всех записей на носителе после power loss.

После повторного mount `/opt`:

1. Не запускайте restore повторно вслепую и не удаляйте остатки. Сначала сделайте
   отдельную копию уцелевших каталогов backup/work.
2. Найдите последний portable pre-restore snapshot и его `.sha256` в
   `/opt/var/backups/nfqws2-recovery`. Если запись успела сохраниться, проверьте
   snapshot командой `nfqws2-recovery verify`; помните, что checksum — integrity,
   не authentication.
3. Проверьте приватные каталоги
   `/opt/var/lib/nfqws2-watchdog/recovery-work/nfqws2-recovery.*`. Там могут
   остаться frozen input, prepared staging и unpacked rollback/state. Не
   публикуйте и не исполняйте их как shell-код; сначала сравните с известной
   доверенной конфигурацией.
4. Восстановите единый согласованный набор из доверенного portable snapshot либо
   вручную из проверенного rollback-state. Учитывайте целевые metadata:
   каталог `/opt/etc/nfqws2` `root:root 0755`, конфиги `root:root 0600`,
   статические списки `root:<service> 0440`, `auto.list`
   `<service>:<service> 0600`.
5. Выполните `/opt/sbin/nfqws2-doctor full`, затем отдельно проверьте состояние
   `S51nfqws2` и daemon watchdog. Не считайте один exit-код upstream status
   доказательством здоровья.

После power loss backup, sidecar или work-dir также могут отсутствовать либо быть
неполными: persistent journal/fsync нет. Если согласованность нельзя доказать,
оставьте службы остановленными и восстанавливайте из внешней доверенной копии.

Параллельный запуск блокируется recovery-lock и завершится `recovery=busy`.
При обычной ошибке без power loss сохраните вывод doctor; после crash сначала
сохраните forensic-копии backup/work и следуйте порядку выше.

## Свободное место и bounded streams

Recovery сохраняет минимум 8 МиБ свободного `/opt` и оставляет дополнительный
небольшой запас для metadata/allocation. Требование считается по фактическому
compressed input и по каждой записи tar/member/rollback, а не по сумме всех
теоретических максимумов. Маленький snapshot поэтому может пройти при примерно
10 МиБ свободного места. Restore требует больше, если велики текущие файлы,
входной набор или обязательный portable pre-restore backup.

Размерные границы остаются fail-closed: gzip не больше 8 МиБ, разжатый tar не
больше 32 МиБ, aggregate members не больше 24 МиБ плюс отдельные per-file caps.
Если живого места меньше одного из этих максимумов, stream получает ещё меньший
лимит из текущего safe headroom; архив-бомба или просто слишком большой snapshot
отклоняется, не получая разрешения съесть защищённый остаток.

DPIlamain не аффилирован с `nfqws2-keenetic`, Entware, Keenetic или Netcraze.
