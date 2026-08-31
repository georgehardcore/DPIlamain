#!/bin/sh

set -u

OPKG=/opt/bin/opkg
[ -x "$OPKG" ] || { printf '%s\n' 'error=entware-opkg-missing'; exit 1; }

if [ -x /opt/sbin/nfqws2-recovery ]; then
    /opt/sbin/nfqws2-recovery snapshot || exit 1
fi

"$OPKG" remove nfqws2-watchdog || {
    printf '%s\n' 'error=watchdog-remove-failed snapshots=preserved' >&2
    exit 1
}
printf '%s\n' 'nfqws2-keenetic and all recovery snapshots were preserved.'
