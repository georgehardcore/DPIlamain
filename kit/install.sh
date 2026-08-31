#!/bin/sh

set -u

SELF_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd) || exit 1
PACKAGE=$SELF_DIR/packages/nfqws2-watchdog_@VERSION@_all.ipk
DOCTOR=$SELF_DIR/doctor.sh
RECOVERY=$SELF_DIR/recovery.sh
OPKG=/opt/bin/opkg
MODE=${1:-install}

case "$MODE" in
    install|--fix-deps) ;;
    *)
        printf '%s\n' 'Usage: ./install.sh [--fix-deps]'
        printf '%s\n' '  no option   check dependencies and install nothing if one is missing'
        printf '%s\n' '  --fix-deps  install only missing named packages, then install watchdog'
        exit 2
        ;;
esac

printf '%s\n' 'nfqws2-watchdog installer for Keenetic/Netcraze + Entware'

package_installed() {
    awk -v wanted="$1" \
        '$1 == wanted && $2 == "-" && NF >= 3 { found=1 } END { exit(found ? 0 : 1) }' \
        "$PACKAGE_LIST_FILE"
}

cleanup() {
    [ -z "${PACKAGE_LIST_FILE:-}" ] || rm -f "$PACKAGE_LIST_FILE" 2>/dev/null || true
}
trap 'cleanup' 0

require_free_space() {
    FREE_KIB=$(df -Pk /opt 2>/dev/null | awk 'NR > 1 { value=$4 } END { print value }')
    case "$FREE_KIB" in
        ''|*[!0-9]*)
            printf '[FAIL] E206 Could not determine free space under /opt (stage=%s).\n' "$1"
            return 1
            ;;
    esac
    if [ "$FREE_KIB" -lt 8192 ]; then
        printf '[FAIL] E206 Low space: %s KiB free, 8192 KiB required (stage=%s).\n' \
            "$FREE_KIB" "$1"
        return 1
    fi
    return 0
}

if [ ! -x "$OPKG" ]; then
    printf '%s\n' '[FAIL] E003 Entware opkg was not found at /opt/bin/opkg.'
    printf '%s\n' '       Install/mount Entware first. This installer never formats storage.'
    exit 1
fi
if [ ! -f "$PACKAGE" ]; then
    printf '%s\n' '[FAIL] E004 The watchdog .ipk is missing from the packages directory.'
    printf '       Expected: %s\n' "$PACKAGE"
    exit 1
fi
if [ ! -f "$DOCTOR" ]; then
    printf '%s\n' '[FAIL] E005 doctor.sh is missing from the recovery kit.'
    exit 1
fi
if [ ! -f "$RECOVERY" ]; then
    printf '%s\n' '[FAIL] E006 recovery.sh is missing from the recovery kit.'
    exit 1
fi

# Fail before package-index or package mutations. Recheck after every operation
# that can consume /opt so a stale preflight cannot turn into an ENOSPC install.
require_free_space initial || exit 1

PACKAGE_LIST_FILE=$(mktemp /tmp/nfqws2-watchdog-packages.XXXXXX 2>/dev/null) || {
    printf '%s\n' '[FAIL] E109 Could not create a private dependency-check file.'
    exit 1
}
chmod 600 "$PACKAGE_LIST_FILE" 2>/dev/null || exit 1
if ! "$OPKG" list-installed > "$PACKAGE_LIST_FILE" 2>/dev/null; then
    printf '%s\n' '[FAIL] E109 opkg could not read the installed-package database.'
    printf '%s\n' '       Repair Entware before using --fix-deps; no packages were changed.'
    exit 1
fi

REQUIRED_PACKAGES='busybox iptables ca-certificates wget-ssl flock nfqws2-keenetic'
MISSING_PACKAGES=
for REQUIRED_PACKAGE in $REQUIRED_PACKAGES; do
    if ! package_installed "$REQUIRED_PACKAGE"; then
        MISSING_PACKAGES="$MISSING_PACKAGES $REQUIRED_PACKAGE"
    fi
done

if [ -n "$MISSING_PACKAGES" ]; then
    printf '[FAIL] E100 Missing Entware packages:%s\n' "$MISSING_PACKAGES"
    if [ "$MODE" != '--fix-deps' ]; then
        printf '%s\n' '       Run ./install.sh --fix-deps to install only these named packages.'
        printf '%s\n' '       No files or router settings were changed.'
        exit 1
    fi

    if printf '%s\n' "$MISSING_PACKAGES" | grep -F ' nfqws2-keenetic' >/dev/null 2>&1 \
        && [ ! -f /opt/etc/opkg/nfqws2-keenetic.conf ]; then
        printf '%s\n' '[FAIL] E105 The official nfqws2-keenetic repository is not configured.'
        printf '%s\n' '       Follow the upstream Keenetic/Netcraze installation guide first:'
        printf '%s\n' '       https://github.com/nfqws/nfqws2-keenetic#установка-на-keeneticnetcraze-и-другие-системы-с-entware'
        printf '%s\n' '       The installer will not add a third-party repository silently.'
        exit 1
    fi

    printf '%s\n' '[INFO] Refreshing package indexes; no installed packages are upgraded.'
    "$OPKG" update || {
        printf '%s\n' '[FAIL] E106 opkg update failed. Check date, DNS, and wget-ssl.'
        exit 1
    }
    require_free_space after-index-refresh || exit 1
    for REQUIRED_PACKAGE in $MISSING_PACKAGES; do
        "$OPKG" --noaction install "$REQUIRED_PACKAGE" >/dev/null 2>&1 || {
            printf '[FAIL] E107 Dependency dry-run failed: %s\n' "$REQUIRED_PACKAGE"
            exit 1
        }
    done
    for REQUIRED_PACKAGE in $MISSING_PACKAGES; do
        require_free_space "before-dependency-$REQUIRED_PACKAGE" || exit 1
        printf '[INFO] Installing dependency: %s\n' "$REQUIRED_PACKAGE"
        "$OPKG" install "$REQUIRED_PACKAGE" || {
            printf '[FAIL] E107 Could not install dependency: %s\n' "$REQUIRED_PACKAGE"
            exit 1
        }
    done
    require_free_space after-dependency-repair || exit 1
fi

if ! "$OPKG" --noaction install "$PACKAGE" >/dev/null 2>&1; then
    printf '%s\n' '[FAIL] E501 Local package dry-run failed; nothing was installed.'
    exit 1
fi

if ! DOCTOR_PREFIX=/opt sh "$DOCTOR" preflight; then
    printf '%s\n' '[FAIL] E200 Preflight failed. Fix the reported items and run installer again.'
    exit 1
fi

# Use the recovery implementation shipped in this verified kit.  An installed
# older release may still contain the former maximum-sized space preflight and
# would make a low-space upgrade impossible before the fixed package is unpacked.
RECOVERY_PREFIX=/opt sh "$RECOVERY" snapshot >/dev/null || {
    printf '%s\n' '[FAIL] E502 Could not create a pre-install snapshot. Installation stopped.'
    exit 1
}

require_free_space before-local-package-install || exit 1

printf '%s\n' '[INFO] Installing the local nfqws2-watchdog package.'
"$OPKG" install "$PACKAGE" || {
    printf '%s\n' '[FAIL] E503 opkg rejected the local watchdog package.'
    exit 1
}

/opt/sbin/nfqws2-recovery snapshot || {
    printf '%s\n' '[FAIL] E504 Package installed, but the first recovery snapshot failed.'
    exit 1
}

if ! /opt/sbin/nfqws2-doctor full; then
    printf '%s\n' '[FAIL] E505 Package installed, but the full health check failed.'
    exit 1
fi

printf '%s\n' '[OK] Installation completed. Save the printed snapshot path off the router.'
