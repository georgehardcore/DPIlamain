#!/bin/sh
# DPIlamain: run as root in Entware. Pin both the release and its digest.
set -u
PATH=/opt/bin:/opt/sbin:/usr/bin:/usr/sbin:/bin:/sbin
export PATH
umask 077
fail() { printf 'Ошибка: %s\n' "$1" >&2; exit 1; }

[ "$(id -u)" = 0 ] || fail 'Войдите в Entware как root.'
[ -x /opt/bin/opkg ] || fail 'Нужен Entware с подключённым /opt.'
bb=/opt/bin/busybox
[ -x "$bb" ] || fail 'Установите busybox в Entware.'
/opt/bin/opkg status nfqws2-keenetic | grep -q '^Status: .* installed$' ||
    fail 'Сначала установите nfqws2-keenetic (шаг 4 инструкции).'
df -Pk /tmp | awk 'NR > 1 {n=$4} END {exit !(n+0 >= 16384)}' ||
    fail 'В /tmp нужно 16 МиБ свободного места.'
stage=$(mktemp -d /tmp/dpilamain.XXXXXX) || fail 'Не удалось создать временную папку.'
case "$stage" in /tmp/dpilamain.??????) ;; *) fail 'Неожиданный временный путь.' ;; esac
trap 'rm -rf "$stage"' EXIT
trap 'exit 1' HUP INT TERM
cd "$stage" || exit 1

printf '%s\n' 'Скачиваем DPIlamain 1.0.0-4…'
wget -O kit.tar.gz 'https://github.com/georgehardcore/DPIlamain/releases/download/v1.0.0-4/nfqws2-recovery-kit-1.0.0-4.tar.gz' ||
    fail 'Проверьте доступ к GitHub, дату и сертификаты роутера.'
printf '%s  kit.tar.gz\n' 'f97ae0eb5fbdcc7e97254e0bc20d7650b72aad306582f4bf62cec9252cb7102a' > SHA256SUMS &&
    "$bb" sha256sum -c SHA256SUMS || fail 'Архив не прошёл проверку SHA-256.'
"$bb" tar -xzf kit.tar.gz || fail 'Ошибка распаковки.'
cd nfqws2-recovery-kit-1.0.0-4 || fail 'Не найден каталог установщика.'
umask 022
sh ./install.sh --fix-deps || fail 'См. сообщение установщика выше.'
/opt/etc/init.d/S52nfqws2-watchdog status || fail 'Проверьте состояние watchdog.'
printf '%s\n' 'Готово. Сохраните резервную копию и её .sha256 на компьютере.'
