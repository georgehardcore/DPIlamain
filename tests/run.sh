#!/bin/sh

set -eu

TEST_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PROJECT_ROOT=$(CDPATH= cd -- "$TEST_DIR/.." && pwd)
WATCHDOG=$PROJECT_ROOT/src/opt/sbin/nfqws2-watchdog
RECOVERY=$PROJECT_ROOT/src/opt/sbin/nfqws2-recovery
DOCTOR=$PROJECT_ROOT/src/opt/sbin/nfqws2-doctor
TEST_ROOT=$(mktemp -d)

cleanup() {
    if [ -n "${WATCHDOG_DAEMON_PID:-}" ]; then
        kill "$WATCHDOG_DAEMON_PID" 2>/dev/null || true
        wait "$WATCHDOG_DAEMON_PID" 2>/dev/null || true
    fi
    if [ -n "${UNRELATED_PID:-}" ]; then
        kill "$UNRELATED_PID" 2>/dev/null || true
        wait "$UNRELATED_PID" 2>/dev/null || true
    fi
    if [ -n "${REAL_WATCHDOG_PID:-}" ]; then
        kill "$REAL_WATCHDOG_PID" 2>/dev/null || true
        wait "$REAL_WATCHDOG_PID" 2>/dev/null || true
    fi
    if [ -n "${MOCK_PID_FILE:-}" ] && [ -r "$MOCK_PID_FILE" ]; then
        CLEANUP_PID=
        IFS= read -r CLEANUP_PID < "$MOCK_PID_FILE" || true
        case "$CLEANUP_PID" in ''|*[!0-9]*) ;; *)
            kill "$CLEANUP_PID" 2>/dev/null || true
            wait "$CLEANUP_PID" 2>/dev/null || true
            ;;
        esac
    fi
    rm -rf "$TEST_ROOT"
}
trap 'cleanup' 0
trap 'exit 130' 1 2 15

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

assert_contains() {
    NEEDLE=$1
    HAYSTACK=$2
    printf '%s\n' "$HAYSTACK" | grep -F "$NEEDLE" >/dev/null || fail "missing: $NEEDLE"
}

PREFIX=$TEST_ROOT/opt
mkdir -p "$PREFIX/bin" "$PREFIX/sbin" "$PREFIX/usr/bin" "$PREFIX/etc/init.d" \
    "$PREFIX/etc/nfqws2/lists" "$PREFIX/var/run" "$PREFIX/var/lib/nfqws2-watchdog"

# Git for Windows does not ship util-linux flock. This tiny test adapter uses
# Perl's real flock(2) on the already-open descriptor, so locks remain attached
# to the parent shell's open file description after the adapter exits.
cat > "$PREFIX/bin/flock" <<'MOCK_FLOCK'
#!/bin/sh
case ${1:-} in
    -n) OP=lock; FD=${2:-} ;;
    -u) OP=unlock; FD=${2:-} ;;
    *) exit 2 ;;
esac
case "$FD" in ''|*[!0-9]*) exit 2 ;; esac
exec perl -MFcntl=:flock -e '
    my ($fd, $op) = @ARGV;
    open(my $fh, ">&=$fd") or exit 2;
    my $flags = $op eq "unlock" ? LOCK_UN : (LOCK_EX | LOCK_NB);
    exit(flock($fh, $flags) ? 0 : 1);
' "$FD" "$OP"
MOCK_FLOCK
chmod 755 "$PREFIX/bin/flock"

# Recovery resolves df through its isolated prefix.  Most tests pass through to
# the host; selected cases emulate the KN-1011 internal storage with 10,280 KiB
# free without relying on the host filesystem's changing capacity.
cat > "$PREFIX/bin/df" <<'MOCK_DF'
#!/bin/sh
if [ -n "${MOCK_DF_FREE_KIB:-}" ]; then
    case "$MOCK_DF_FREE_KIB" in ''|*[!0-9]*) exit 2 ;; esac
    MOCK_DF_REPORTED_KIB=$MOCK_DF_FREE_KIB
    if [ -n "${MOCK_DF_TRACK_PATH:-}" ] && [ -n "${MOCK_DF_BASE_USED_KIB:-}" ]; then
        case "$MOCK_DF_BASE_USED_KIB" in ''|*[!0-9]*) exit 2 ;; esac
        MOCK_DF_USED_KIB=$(/usr/bin/du -sk "$MOCK_DF_TRACK_PATH" 2>/dev/null \
            | awk 'NR == 1 { print $1 }') || exit 2
        case "$MOCK_DF_USED_KIB" in ''|*[!0-9]*) exit 2 ;; esac
        if [ "$MOCK_DF_USED_KIB" -ge "$MOCK_DF_BASE_USED_KIB" ]; then
            MOCK_DF_DELTA_KIB=$((MOCK_DF_USED_KIB - MOCK_DF_BASE_USED_KIB))
            if [ "$MOCK_DF_DELTA_KIB" -ge "$MOCK_DF_REPORTED_KIB" ]; then
                MOCK_DF_REPORTED_KIB=0
            else
                MOCK_DF_REPORTED_KIB=$((MOCK_DF_REPORTED_KIB - MOCK_DF_DELTA_KIB))
            fi
        else
            MOCK_DF_REPORTED_KIB=$((MOCK_DF_REPORTED_KIB \
                + MOCK_DF_BASE_USED_KIB - MOCK_DF_USED_KIB))
        fi
    fi
    if [ -n "${MOCK_DF_CAP_FILE:-}" ] && [ -r "$MOCK_DF_CAP_FILE" ]; then
        MOCK_DF_CAP_KIB=
        IFS= read -r MOCK_DF_CAP_KIB < "$MOCK_DF_CAP_FILE" || exit 2
        case "$MOCK_DF_CAP_KIB" in ''|*[!0-9]*) exit 2 ;; esac
        if [ "$MOCK_DF_REPORTED_KIB" -gt "$MOCK_DF_CAP_KIB" ]; then
            MOCK_DF_REPORTED_KIB=$MOCK_DF_CAP_KIB
        fi
    fi
    printf '%s\n' 'Filesystem 1024-blocks Used Available Capacity Mounted on'
    printf 'mockfs 999999 0 %s 0%% /mock\n' "$MOCK_DF_REPORTED_KIB"
    exit 0
fi
exec /usr/bin/df "$@"
MOCK_DF
chmod 755 "$PREFIX/bin/df"

# Match the real KN-1011 BusyBox surface: stat has -l/-t but no GNU -c
# formatter.  Every product script prepends this isolated prefix to PATH, while
# the test harness itself can still use the host stat for fixture assertions.
cat > "$PREFIX/bin/stat" <<'MOCK_STAT'
#!/bin/sh
case ${1:-} in
    -c|-Lc) exit 2 ;;
    -t)
        [ "${MOCK_STAT_NO_TERSE:-0}" != 1 ] || exit 2
        exec /usr/bin/stat -c '%n %s %b %f %u %g %D %i %h %t %T %X %Y %Z %o' "${2:-}"
        ;;
    -Lt)
        [ "${MOCK_STAT_NO_TERSE:-0}" != 1 ] \
            && [ "${MOCK_STAT_NO_FOLLOW_TERSE:-0}" != 1 ] || exit 2
        if [ "${MOCK_STAT_IDENTITY_MISMATCH:-0}" = 1 ]; then
            /usr/bin/stat -L -c '%n %s %b %f %u %g %D %i %h %t %T %X %Y %Z %o' "${2:-}" \
                | awk '{$7 = ($7 == "0" ? "1" : "0"); print}'
            exit $?
        fi
        exec /usr/bin/stat -L -c '%n %s %b %f %u %g %D %i %h %t %T %X %Y %Z %o' "${2:-}"
        ;;
esac
exec /usr/bin/stat "$@"
MOCK_STAT
chmod 755 "$PREFIX/bin/stat"

# Normally this is a transparent host-ls adapter.  Selected tests force the
# last-resort metadata path and inject exact C-locale permission strings,
# including every setuid/setgid/sticky spelling.
cat > "$PREFIX/bin/ls" <<'MOCK_LS'
#!/bin/sh
MOCK_LS_LAST=
for MOCK_LS_ARG in "$@"; do MOCK_LS_LAST=$MOCK_LS_ARG; done
if [ -n "${MOCK_LS_METADATA_PATH:-}" ] \
    && [ "$MOCK_LS_LAST" = "$MOCK_LS_METADATA_PATH" ]; then
    printf '%s 1 %s %s 0 Jan 1 00:00 %s\n' \
        "$MOCK_LS_METADATA_MODE" "$MOCK_LS_METADATA_UID" \
        "$MOCK_LS_METADATA_GID" "$MOCK_LS_LAST"
    exit 0
fi
exec /usr/bin/ls "$@"
MOCK_LS
chmod 755 "$PREFIX/bin/ls"

# Exercise the same explicit BusyBox multiplexer used on the KN-1011.  The
# adapter delegates to Git-for-Windows host tools, except that dd remains
# replaceable by the later fault-injection fixture in this isolated prefix.
cat > "$PREFIX/bin/busybox" <<'MOCK_BUSYBOX'
#!/bin/sh
[ "$#" -ge 1 ] || exit 2
MOCK_BUSYBOX_APPLET=$1
shift
if [ "${MOCK_BUSYBOX_FAIL_APPLET:-}" = "$MOCK_BUSYBOX_APPLET" ]; then
    exit 99
fi
case "$MOCK_BUSYBOX_APPLET" in
    --list)
        printf '%s\n' dd gzip mkfifo sha256sum stat tar
        ;;
    dd)
        if [ -n "${MOCK_BUSYBOX_DD_OVERRIDE:-}" ]; then
            exec "$MOCK_BUSYBOX_DD_OVERRIDE" "$@"
        fi
        exec /usr/bin/dd "$@"
        ;;
    stat)
        MOCK_BUSYBOX_DIR=${0%/*}
        exec "$MOCK_BUSYBOX_DIR/stat" "$@"
        ;;
    gzip|mkfifo|sha256sum|tar)
        exec "/usr/bin/$MOCK_BUSYBOX_APPLET" "$@"
        ;;
    *) exit 127 ;;
esac
MOCK_BUSYBOX
chmod 755 "$PREFIX/bin/busybox"

# These commands are absent or incompatible on the target router.  Poisoning
# their unqualified names makes any accidental dependency observable instead
# of silently letting the richer host environment hide it.
cat > "$PREFIX/bin/tar" <<'MOCK_POISON_TAR'
#!/bin/sh
: > "$MOCK_UNQUALIFIED_TAR_MARKER"
exit 99
MOCK_POISON_TAR
cat > "$PREFIX/bin/cksum" <<'MOCK_POISON_CKSUM'
#!/bin/sh
: > "$MOCK_CKSUM_MARKER"
exit 99
MOCK_POISON_CKSUM
cat > "$PREFIX/bin/nohup" <<'MOCK_POISON_NOHUP'
#!/bin/sh
: > "$MOCK_NOHUP_MARKER"
exit 99
MOCK_POISON_NOHUP
cat > "$PREFIX/bin/dd" <<'MOCK_POISON_DD'
#!/bin/sh
: > "$MOCK_UNQUALIFIED_DD_MARKER"
exit 99
MOCK_POISON_DD
cat > "$PREFIX/bin/sha256sum" <<'MOCK_POISON_SHA256SUM'
#!/bin/sh
: > "$MOCK_UNQUALIFIED_SHA256_MARKER"
exit 99
MOCK_POISON_SHA256SUM
chmod 755 "$PREFIX/bin/tar" "$PREFIX/bin/cksum" "$PREFIX/bin/nohup" \
    "$PREFIX/bin/dd" "$PREFIX/bin/sha256sum"

mock_free_space() {
    MOCK_DF_FREE_KIB=$1
    MOCK_DF_TRACK_PATH=$PREFIX
    MOCK_DF_BASE_USED_KIB=$(/usr/bin/du -sk "$PREFIX" | awk 'NR == 1 { print $1 }')
    export MOCK_DF_FREE_KIB MOCK_DF_TRACK_PATH MOCK_DF_BASE_USED_KIB
}

clear_mock_free_space() {
    unset MOCK_DF_FREE_KIB MOCK_DF_TRACK_PATH MOCK_DF_BASE_USED_KIB \
        MOCK_DF_CAP_FILE
}

MOCK_SERVICE_STATE=$TEST_ROOT/service-state
MOCK_RESTART_FIX=$TEST_ROOT/restart-fix
MOCK_OPKG_AVAILABLE=$TEST_ROOT/opkg-available
MOCK_CALLS=$TEST_ROOT/calls.log
MOCK_WATCHDOG_STATE=$TEST_ROOT/watchdog-state
MOCK_QUEUE_FILE=$TEST_ROOT/queue-num
MOCK_START_ENABLED=$TEST_ROOT/start-enabled
MOCK_STATUS_EMPTY_PACKAGE=$TEST_ROOT/status-empty-package
MOCK_OPKG_MODE=$TEST_ROOT/opkg-mode
MOCK_PIDOF_MODE=$TEST_ROOT/pidof-mode
MOCK_PID_FILE=$PREFIX/var/run/nfqws2.pid
MOCK_NFQWS_BIN=$PREFIX/usr/bin/nfqws2
MOCK_NFQWS_SERVICE=$PREFIX/etc/init.d/S51nfqws2
MOCK_UNQUALIFIED_TAR_MARKER=$TEST_ROOT/unqualified-tar-called
MOCK_CKSUM_MARKER=$TEST_ROOT/cksum-called
MOCK_NOHUP_MARKER=$TEST_ROOT/nohup-called
MOCK_UNQUALIFIED_DD_MARKER=$TEST_ROOT/unqualified-dd-called
MOCK_UNQUALIFIED_SHA256_MARKER=$TEST_ROOT/unqualified-sha256-called
MOCK_UPGRADE_CONFIG_FLAG=$TEST_ROOT/upgrade-change-config
MOCK_UPGRADE_CONFIG_PATH=$PREFIX/etc/nfqws2/nfqws2.conf
TEST_LIST_DIR=$PREFIX/etc/nfqws2/lists
export MOCK_SERVICE_STATE MOCK_RESTART_FIX MOCK_OPKG_AVAILABLE MOCK_CALLS \
    MOCK_WATCHDOG_STATE MOCK_QUEUE_FILE TEST_LIST_DIR MOCK_START_ENABLED \
    MOCK_STATUS_EMPTY_PACKAGE MOCK_OPKG_MODE MOCK_PIDOF_MODE MOCK_PID_FILE \
    MOCK_NFQWS_BIN MOCK_NFQWS_SERVICE MOCK_UNQUALIFIED_TAR_MARKER \
    MOCK_CKSUM_MARKER MOCK_NOHUP_MARKER MOCK_UNQUALIFIED_DD_MARKER \
    MOCK_UNQUALIFIED_SHA256_MARKER MOCK_UPGRADE_CONFIG_FLAG \
    MOCK_UPGRADE_CONFIG_PATH
export NFQWS_ALLOW_SCRIPT_IDENTITY=1
RECOVERY_SERVICE_UID=$(id -u)
RECOVERY_SERVICE_GID=$(id -g)
export RECOVERY_SERVICE_UID RECOVERY_SERVICE_GID
printf 'down\n' > "$MOCK_SERVICE_STATE"
printf 'running\n' > "$MOCK_WATCHDOG_STATE"
printf '300\n' > "$MOCK_QUEUE_FILE"
printf '0\n' > "$MOCK_RESTART_FIX"
printf '0\n' > "$MOCK_OPKG_AVAILABLE"
printf '1\n' > "$MOCK_START_ENABLED"
: > "$MOCK_STATUS_EMPTY_PACKAGE"
printf 'normal\n' > "$MOCK_OPKG_MODE"
printf 'normal\n' > "$MOCK_PIDOF_MODE"
: > "$MOCK_CALLS"

cat > "$MOCK_NFQWS_BIN" <<'MOCK_NFQWS'
#!/bin/sh
trap 'exit 0' 1 2 15
while :; do sleep 1; done
MOCK_NFQWS

cat > "$PREFIX/etc/init.d/S51nfqws2" <<'MOCK_SERVICE'
#!/bin/sh
stop_process() {
    SERVICE_PID=
    [ ! -r "$MOCK_PID_FILE" ] || IFS= read -r SERVICE_PID < "$MOCK_PID_FILE" || true
    case "$SERVICE_PID" in ''|*[!0-9]*) ;; *) kill -15 "$SERVICE_PID" 2>/dev/null || true ;; esac
    rm -f "$MOCK_PID_FILE"
    printf 'down\n' > "$MOCK_SERVICE_STATE"
}
start_process() {
    [ "$(cat "$MOCK_START_ENABLED")" = 1 ] || { printf 'up\n' > "$MOCK_SERVICE_STATE"; return 0; }
    "$MOCK_NFQWS_BIN" &
    SERVICE_PID=$!
    printf '%s\n' "$SERVICE_PID" > "$MOCK_PID_FILE" || return 1
    printf 'up\n' > "$MOCK_SERVICE_STATE"
}
case ${1:-} in
    # Deliberately emulate upstream: status text changes, exit code stays zero.
    status) printf 'Service NFQWS2 is %s\n' "$(cat "$MOCK_SERVICE_STATE")"; exit 0 ;;
    restart)
        printf 'service restart\n' >> "$MOCK_CALLS"
        stop_process
        if [ "$(cat "$MOCK_RESTART_FIX")" = 1 ]; then start_process; fi
        ;;
    stop) printf 'service stop\n' >> "$MOCK_CALLS"; stop_process ;;
    start)
        printf 'service start\n' >> "$MOCK_CALLS"
        start_process
        ;;
    *) exit 2 ;;
esac
MOCK_SERVICE

cat > "$PREFIX/etc/init.d/S52nfqws2-watchdog" <<'MOCK_WATCHDOG_SERVICE'
#!/bin/sh
case ${1:-} in
    daemon-status) [ "$(cat "$MOCK_WATCHDOG_STATE")" = running ] ;;
    status)
        [ "$(cat "$MOCK_WATCHDOG_STATE")" = running ] \
            && [ "$(cat "$MOCK_SERVICE_STATE")" = up ]
        ;;
    stop)
        printf 'watchdog stop\n' >> "$MOCK_CALLS"
        printf 'stopped\n' > "$MOCK_WATCHDOG_STATE"
        ;;
    start)
        printf 'watchdog start\n' >> "$MOCK_CALLS"
        printf 'running\n' > "$MOCK_WATCHDOG_STATE"
        ;;
    *) exit 2 ;;
esac
MOCK_WATCHDOG_SERVICE

cat > "$PREFIX/bin/pidof" <<'MOCK_PIDOF'
#!/bin/sh
case "$(cat "$MOCK_PIDOF_MODE")" in
    rc2) exit 2 ;;
esac
PID=
[ ! -r "$MOCK_PID_FILE" ] || IFS= read -r PID < "$MOCK_PID_FILE" || true
case "$PID" in ''|*[!0-9]*) exit 1 ;; esac
kill -0 "$PID" 2>/dev/null || exit 1
if [ "$(cat "$MOCK_PIDOF_MODE")" = duplicate ]; then
    printf '%s %s\n' "$PID" "$PID"
else
    printf '%s\n' "$PID"
fi
MOCK_PIDOF

cat > "$PREFIX/sbin/iptables-save" <<'MOCK_RULES'
#!/bin/sh
printf '%s\n' "-A NFQWS2_TEST -j NFQUEUE --queue-num $(cat "$MOCK_QUEUE_FILE")"
MOCK_RULES

cat > "$PREFIX/bin/opkg" <<'MOCK_OPKG'
#!/bin/sh
printf '%s\n' "$*" >> "$MOCK_CALLS"
case ${1:-} in
    list-installed)
        [ "$(cat "$MOCK_OPKG_MODE")" != query-error ] || exit 2
        EMPTY_PACKAGE=$(cat "$MOCK_STATUS_EMPTY_PACKAGE")
        if [ -n "${2:-}" ]; then
            [ "$2" != "$EMPTY_PACKAGE" ] || exit 0
            printf '%s - 1.2.5-1\n' "$2"
        else
            for PACKAGE_NAME in busybox iptables ca-certificates wget-ssl flock nfqws2-keenetic; do
                [ "$PACKAGE_NAME" = "$EMPTY_PACKAGE" ] \
                    || printf '%s - 1.2.5-1\n' "$PACKAGE_NAME"
            done
        fi
        ;;
    status)
        [ "${2:-}" != "$(cat "$MOCK_STATUS_EMPTY_PACKAGE")" ] || exit 0
        printf 'Package: %s\nVersion: 1.2.5-1\nStatus: install user installed\n' "${2:-unknown}"
        ;;
    update) exit 0 ;;
    list-upgradable)
        if [ "$(cat "$MOCK_OPKG_AVAILABLE")" = 1 ]; then
            printf '%s\n' 'nfqws2-keenetic - 1.2.5-1 - 1.2.6-1'
        fi
        ;;
    --noaction)
        [ "${2:-}" = upgrade ] && [ "${3:-}" = nfqws2-keenetic ]
        ;;
    upgrade)
        [ "${2:-}" = nfqws2-keenetic ] || exit 9
        if [ -e "$MOCK_UPGRADE_CONFIG_FLAG" ]; then
            printf '%s\n' '# changed-by-targeted-upgrade' >> "$MOCK_UPGRADE_CONFIG_PATH"
        fi
        printf '1\n' > "$MOCK_START_ENABLED"
        "$MOCK_NFQWS_SERVICE" start >/dev/null
        ;;
    *) exit 0 ;;
esac
MOCK_OPKG

chmod 755 "$PREFIX/etc/init.d/S51nfqws2" \
    "$PREFIX/etc/init.d/S52nfqws2-watchdog" "$PREFIX/bin/pidof" \
    "$PREFIX/sbin/iptables-save" "$PREFIX/bin/opkg" "$MOCK_NFQWS_BIN"

cat > "$PREFIX/etc/nfqws2/nfqws2.conf" <<'NFQWS_CONF'
NFQUEUE_NUM=300
MODE_AUTO=1
NFQWS_CONF
for LIST_NAME in user.list auto.list exclude.list ipset.list ipset_exclude.list; do
    printf '# test\n' > "$PREFIX/etc/nfqws2/lists/$LIST_NAME"
done
printf 'never-copy-me\n' > "$PREFIX/etc/nfqws2/secret.key"

cat > "$PREFIX/etc/nfqws2-watchdog.conf" <<'WATCHDOG_CONF'
WATCH_INTERVAL=1
FAILURE_THRESHOLD=3
RESTART_WAIT=0
RESTART_COOLDOWN=900
AUTO_UPGRADE=1
UPDATE_COOLDOWN=86400
MIN_FREE_KIB=1
MAX_LOG_BYTES=4096
WATCHDOG_CONF

"$MOCK_NFQWS_SERVICE" start >/dev/null

STATUS_OUTPUT=$(WATCHDOG_PREFIX="$PREFIX" "$WATCHDOG" dry-run)
assert_contains 'health=ok' "$STATUS_OUTPUT"
printf '%s\n' 'ok - healthy structural check'

printf '0\n' > "$PREFIX/var/lib/nfqws2-watchdog/consecutive_failures"
STATE_MTIME_BEFORE=$(stat -c '%Y' "$PREFIX/var/lib/nfqws2-watchdog/consecutive_failures")
sleep 1
WATCHDOG_PREFIX="$PREFIX" "$WATCHDOG" once >/dev/null
STATE_MTIME_AFTER=$(stat -c '%Y' "$PREFIX/var/lib/nfqws2-watchdog/consecutive_failures")
[ "$STATE_MTIME_BEFORE" = "$STATE_MTIME_AFTER" ] \
    || fail 'healthy zero counter was rewritten on every cycle'
printf '09\n' > "$PREFIX/var/lib/nfqws2-watchdog/consecutive_failures"
WATCHDOG_PREFIX="$PREFIX" "$WATCHDOG" once >/dev/null
[ "$(cat "$PREFIX/var/lib/nfqws2-watchdog/consecutive_failures")" = 0 ] \
    || fail 'leading-zero state was not repaired safely'
printf '%s\n' 'ok - healthy cycles avoid writes and malformed numeric state is repaired'

WATCH_INTERVAL=60 WATCHDOG_PREFIX="$PREFIX" "$WATCHDOG" run &
WATCHDOG_DAEMON_PID=$!
DAEMON_READY=0
for DAEMON_WAIT in 1 2 3 4 5; do
    if [ -r "$PREFIX/var/run/nfqws2-watchdog-daemon.owner" ]; then
        DAEMON_READY=1
        break
    fi
    sleep 1
done
[ "$DAEMON_READY" -eq 1 ] || fail 'watchdog daemon did not reach its idle interval'
MANUAL_ONCE_READY=0
for MANUAL_ONCE_WAIT in 1 2 3 4 5; do
    if MANUAL_ONCE_OUTPUT=$(WATCHDOG_PREFIX="$PREFIX" "$WATCHDOG" once 2>&1); then
        MANUAL_ONCE_READY=1
        break
    fi
    assert_contains 'watchdog=busy' "$MANUAL_ONCE_OUTPUT"
    sleep 1
done
[ "$MANUAL_ONCE_READY" -eq 1 ] || fail 'manual once never observed the daemon idle'
MANUAL_STATUS_OUTPUT=$(WATCHDOG_PREFIX="$PREFIX" "$WATCHDOG" dry-run)
assert_contains 'health=ok' "$MANUAL_STATUS_OUTPUT"
kill "$WATCHDOG_DAEMON_PID" 2>/dev/null || true
wait "$WATCHDOG_DAEMON_PID" 2>/dev/null || true
WATCHDOG_DAEMON_PID=
printf '%s\n' 'ok - manual once works while the daemon is sleeping'

"$MOCK_NFQWS_SERVICE" stop >/dev/null
sleep 30 &
UNRELATED_PID=$!
printf '%s\n' "$UNRELATED_PID" > "$MOCK_PID_FILE"
if WATCHDOG_PREFIX="$PREFIX" "$WATCHDOG" dry-run >/dev/null 2>&1; then
    fail 'pidfile pointing to an unrelated live process was accepted'
fi
kill "$UNRELATED_PID" 2>/dev/null || true
wait "$UNRELATED_PID" 2>/dev/null || true
UNRELATED_PID=
rm -f "$MOCK_PID_FILE"
"$MOCK_NFQWS_SERVICE" start >/dev/null
printf '%s\n' 'ok - unrelated PID cannot satisfy nfqws process identity'

: > "$MOCK_CALLS"
printf 'rc2\n' > "$MOCK_PIDOF_MODE"
if WATCHDOG_PREFIX="$PREFIX" "$WATCHDOG" once >/dev/null 2>&1; then
    fail 'pidof operational failure was accepted as an empty process set'
fi
if grep -F 'service stop' "$MOCK_CALLS" >/dev/null; then
    fail 'pidof operational failure triggered a service mutation'
fi
printf 'duplicate\n' > "$MOCK_PIDOF_MODE"
if WATCHDOG_PREFIX="$PREFIX" "$WATCHDOG" once >/dev/null 2>&1; then
    fail 'duplicate nfqws process discovery was accepted'
fi
if grep -F 'service stop' "$MOCK_CALLS" >/dev/null; then
    fail 'ambiguous process discovery triggered a service mutation'
fi
printf 'normal\n' > "$MOCK_PIDOF_MODE"
printf '0\n' > "$PREFIX/var/lib/nfqws2-watchdog/consecutive_failures"
printf '%s\n' 'ok - pidof errors and ambiguous process sets fail closed'

printf '3000\n' > "$MOCK_QUEUE_FILE"
if WATCHDOG_PREFIX="$PREFIX" "$WATCHDOG" dry-run >/dev/null 2>&1; then
    fail 'queue 300 incorrectly matched queue 3000 as a substring'
fi
printf '300\n' > "$MOCK_QUEUE_FILE"
printf '%s\n' 'ok - NFQUEUE number uses exact token matching'

FORCE_OUTPUT=$(WATCHDOG_PREFIX="$PREFIX" "$WATCHDOG" force)
assert_contains 'May the NFQUEUE be with you.' "$FORCE_OUTPUT"
printf '%s\n' 'ok - force easter egg is read-only'

BASELINE_OUTPUT=$(WATCHDOG_PREFIX="$PREFIX" "$WATCHDOG" baseline)
assert_contains 'baseline=stable test=VK-300' "$BASELINE_OUTPUT"
RAIN_OUTPUT=$(WATCHDOG_PREFIX="$PREFIX" "$WATCHDOG" rain)
assert_contains 'like tears in rain. — Rutger Hauer' "$RAIN_OUTPUT"
printf '%s\n' 'ok - baseline and rain commands are present'

cp "$PREFIX/etc/nfqws2-watchdog.conf" "$TEST_ROOT/watchdog.conf.clean"
INJECTION_SENTINEL=$TEST_ROOT/config-was-executed
{
    printf 'AUTO_UPGRADE=1\n'
    printf ': > "%s"\n' "$INJECTION_SENTINEL"
} > "$PREFIX/etc/nfqws2-watchdog.conf"
WATCHDOG_PREFIX="$PREFIX" "$WATCHDOG" force >/dev/null
[ ! -e "$INJECTION_SENTINEL" ] || fail 'watchdog executed configuration as shell code'
mv "$TEST_ROOT/watchdog.conf.clean" "$PREFIX/etc/nfqws2-watchdog.conf"
printf '%s\n' 'ok - watchdog config is parsed as data, not sourced as code'

DOCTOR_OUTPUT=$(DOCTOR_PREFIX="$PREFIX" "$DOCTOR" preflight)
assert_contains 'SUMMARY' "$DOCTOR_OUTPUT"
assert_contains 'fail=0' "$DOCTOR_OUTPUT"
assert_contains 'E110 busybox recovery surface is operational' "$DOCTOR_OUTPUT"
printf '%s\n' 'ok - dependency doctor preflight with BusyBox terse stat'

MOCK_BUSYBOX_FAIL_APPLET=tar
export MOCK_BUSYBOX_FAIL_APPLET
BUSYBOX_GATE_OUTPUT=$(DOCTOR_PREFIX="$PREFIX" "$DOCTOR" preflight 2>&1 || true)
assert_contains '[FAIL] E110 busybox-capability=tar-create' "$BUSYBOX_GATE_OUTPUT"
unset MOCK_BUSYBOX_FAIL_APPLET
MOCK_STAT_NO_FOLLOW_TERSE=1
export MOCK_STAT_NO_FOLLOW_TERSE
BUSYBOX_STAT_OUTPUT=$(DOCTOR_PREFIX="$PREFIX" "$DOCTOR" preflight 2>&1 || true)
assert_contains '[FAIL] E110 busybox-capability=stat-follow-terse' "$BUSYBOX_STAT_OUTPUT"
unset MOCK_STAT_NO_FOLLOW_TERSE
MOCK_STAT_IDENTITY_MISMATCH=1
export MOCK_STAT_IDENTITY_MISMATCH
BUSYBOX_STAT_ID_OUTPUT=$(DOCTOR_PREFIX="$PREFIX" "$DOCTOR" preflight 2>&1 || true)
assert_contains '[FAIL] E110 busybox-capability=stat-identity' "$BUSYBOX_STAT_ID_OUTPUT"
unset MOCK_STAT_IDENTITY_MISMATCH
printf '%s\n' 'ok - doctor rejects incomplete BusyBox applets and broken stat identity semantics'

MOCK_STAT_NO_TERSE=1
MOCK_LS_METADATA_PATH=$PREFIX/etc/nfqws2-watchdog.conf
MOCK_LS_METADATA_MODE=-rwSr-s--T
MOCK_LS_METADATA_UID=123
MOCK_LS_METADATA_GID=456
export MOCK_STAT_NO_TERSE MOCK_LS_METADATA_PATH MOCK_LS_METADATA_MODE \
    MOCK_LS_METADATA_UID MOCK_LS_METADATA_GID
SPECIAL_FILE_OUTPUT=$(DOCTOR_PREFIX="$PREFIX" "$DOCTOR" full 2>&1 || true)
assert_contains "metadata=7650 123 456" "$SPECIAL_FILE_OUTPUT"

MOCK_LS_METADATA_PATH=$PREFIX/var/lib/nfqws2-watchdog
MOCK_LS_METADATA_MODE=drwsr-Sr-t
SPECIAL_DIR_OUTPUT=$(DOCTOR_PREFIX="$PREFIX" "$DOCTOR" full 2>&1 || true)
assert_contains "metadata=7745 123 456" "$SPECIAL_DIR_OUTPUT"

MOCK_LS_METADATA_MODE=-rwxrwxrwx?
INVALID_MODE_OUTPUT=$(DOCTOR_PREFIX="$PREFIX" "$DOCTOR" full 2>&1 || true)
assert_contains "metadata=unknown unknown unknown" "$INVALID_MODE_OUTPUT"
unset MOCK_STAT_NO_TERSE MOCK_LS_METADATA_PATH MOCK_LS_METADATA_MODE \
    MOCK_LS_METADATA_UID MOCK_LS_METADATA_GID
printf '%s\n' 'ok - ls metadata fallback decodes special bits and rejects malformed modes'

printf 'nfqws2-keenetic\n' > "$MOCK_STATUS_EMPTY_PACKAGE"
EMPTY_PACKAGE_OUTPUT=$(DOCTOR_PREFIX="$PREFIX" "$DOCTOR" preflight 2>&1 || true)
assert_contains '[FAIL] E105 missing-package=nfqws2-keenetic' "$EMPTY_PACKAGE_OUTPUT"
: > "$MOCK_STATUS_EMPTY_PACKAGE"
printf '%s\n' 'ok - empty list-installed output is not a false installed package'

printf 'query-error\n' > "$MOCK_OPKG_MODE"
OPKG_ERROR_OUTPUT=$(DOCTOR_PREFIX="$PREFIX" "$DOCTOR" deps 2>&1 || true)
assert_contains '[FAIL] E109 opkg installed-package query failed' "$OPKG_ERROR_OUTPUT"
if printf '%s\n' "$OPKG_ERROR_OUTPUT" | grep -F 'missing-package=busybox' >/dev/null; then
    fail 'opkg query failure was misreported as missing packages'
fi
printf 'normal\n' > "$MOCK_OPKG_MODE"
mv "$PREFIX/bin/flock" "$PREFIX/bin/flock.disabled"
MISSING_FLOCK_OUTPUT=$(DOCTOR_PREFIX="$PREFIX" "$DOCTOR" deps 2>&1 || true)
assert_contains '[FAIL] E208 flock executable is missing' "$MISSING_FLOCK_OUTPUT"
mv "$PREFIX/bin/flock.disabled" "$PREFIX/bin/flock"
printf '%s\n' 'ok - doctor deps distinguishes query errors and missing executables'

"$MOCK_NFQWS_SERVICE" stop >/dev/null
: > "$MOCK_CALLS"
printf '9999999999999999999\n' > "$PREFIX/var/lib/nfqws2-watchdog/last_restart_epoch"
WATCHDOG_PREFIX="$PREFIX" "$WATCHDOG" once >/dev/null 2>&1 || true
if grep -F 'service start' "$MOCK_CALLS" >/dev/null; then
    fail 'invalid future-sized timestamp caused a restart storm'
fi
REBASING_VALUE=$(cat "$PREFIX/var/lib/nfqws2-watchdog/last_restart_epoch")
case "$REBASING_VALUE" in ''|*[!0-9]*) fail 'invalid restart timestamp was not rebased' ;; esac
"$MOCK_NFQWS_SERVICE" start >/dev/null
printf '0\n' > "$PREFIX/var/lib/nfqws2-watchdog/consecutive_failures"
printf '0\n' > "$PREFIX/var/lib/nfqws2-watchdog/last_restart_epoch"
printf '%s\n' 'ok - invalid timestamp is rebased without a restart storm'

"$MOCK_NFQWS_SERVICE" stop >/dev/null
printf '1\n' > "$MOCK_START_ENABLED"
WATCHDOG_PREFIX="$PREFIX" "$WATCHDOG" once >/dev/null
[ "$(cat "$MOCK_SERVICE_STATE")" = up ] || fail 'restart did not recover service'
[ "$(cat "$PREFIX/var/lib/nfqws2-watchdog/consecutive_failures")" = 0 ] \
    || fail 'failure counter was not reset'
grep -F 'service stop' "$MOCK_CALLS" >/dev/null || fail 'restart stop phase was not attempted'
grep -F 'service start' "$MOCK_CALLS" >/dev/null || fail 'restart start phase was not attempted'
printf '%s\n' 'ok - first failure restart and recovery'

# Simulate an ordinary daemon crash that leaves S51's regular pidfile behind.
# The watchdog may remove it only after two clean process discoveries and must
# then recover the service without handing the stale PID to S51.
STALE_NFQWS_PID=$(cat "$MOCK_PID_FILE")
kill -15 "$STALE_NFQWS_PID" 2>/dev/null || fail 'could not stop mock nfqws for stale-pidfile test'
for STALE_WAIT in 1 2 3 4 5; do
    kill -0 "$STALE_NFQWS_PID" 2>/dev/null || break
    sleep 1
done
kill -0 "$STALE_NFQWS_PID" 2>/dev/null \
    && fail 'mock nfqws did not stop for stale-pidfile test'
: > "$MOCK_CALLS"
printf '0\n' > "$PREFIX/var/lib/nfqws2-watchdog/consecutive_failures"
printf '0\n' > "$PREFIX/var/lib/nfqws2-watchdog/last_restart_epoch"
WATCHDOG_PREFIX="$PREFIX" "$WATCHDOG" once >/dev/null
[ "$(cat "$MOCK_SERVICE_STATE")" = up ] || fail 'stale pidfile blocked crash recovery'
NEW_NFQWS_PID=$(cat "$MOCK_PID_FILE")
[ "$NEW_NFQWS_PID" != "$STALE_NFQWS_PID" ] || fail 'stale pidfile was not replaced'
grep -F 'service stop' "$MOCK_CALLS" >/dev/null \
    || fail 'stale-pidfile recovery did not clean upstream rules'
grep -F 'service start' "$MOCK_CALLS" >/dev/null \
    || fail 'stale-pidfile recovery did not start nfqws2'
printf '%s\n' 'ok - dead stale pidfile is repaired only after clean discovery'

: > "$MOCK_CALLS"
"$MOCK_NFQWS_SERVICE" stop >/dev/null
printf '0\n' > "$MOCK_START_ENABLED"
printf '1\n' > "$MOCK_OPKG_AVAILABLE"
printf '2\n' > "$PREFIX/var/lib/nfqws2-watchdog/consecutive_failures"
date '+%s' > "$PREFIX/var/lib/nfqws2-watchdog/last_restart_epoch"
printf '0\n' > "$PREFIX/var/lib/nfqws2-watchdog/last_update_epoch"
: > "$MOCK_UPGRADE_CONFIG_FLAG"
WATCHDOG_PREFIX="$PREFIX" "$WATCHDOG" once >/dev/null
rm -f "$MOCK_UPGRADE_CONFIG_FLAG"
grep -Fx 'upgrade nfqws2-keenetic' "$MOCK_CALLS" >/dev/null \
    || fail 'targeted upgrade was not called'
if grep -Fx 'upgrade' "$MOCK_CALLS" >/dev/null; then
    fail 'blanket opkg upgrade was called'
fi
grep -Fx -- '--noaction upgrade nfqws2-keenetic' "$MOCK_CALLS" >/dev/null \
    || fail 'opkg dry-run was not called before upgrade'
[ "$(cat "$PREFIX/var/lib/nfqws2-watchdog/consecutive_failures")" = 0 ] \
    || fail 'successful targeted update did not reset failures'
[ -f "$PREFIX/var/backups/nfqws2-watchdog"/*/nfqws2/lists/auto.list ] \
    || fail 'nested official lists were not backed up'
[ ! -e "$PREFIX/var/backups/nfqws2-watchdog"/*/nfqws2/secret.key ] \
    || fail 'non-whitelisted file leaked into backup'
grep -F 'action=upgrade notice=config-changed backup=retained' \
    "$PREFIX/var/log/nfqws2-watchdog.log" >/dev/null \
    || fail 'BusyBox sha256sum did not detect the upgrade config change'
[ ! -e "$MOCK_CKSUM_MARKER" ] \
    || fail 'watchdog called unavailable cksum instead of BusyBox sha256sum'
[ ! -e "$MOCK_UNQUALIFIED_SHA256_MARKER" ] \
    || fail 'watchdog bypassed the BusyBox sha256sum multiplexer'
[ ! -e "$MOCK_UNQUALIFIED_DD_MARKER" ] \
    || fail 'watchdog backup bypassed the BusyBox dd multiplexer'
printf '%s\n' 'ok - threshold, backup, targeted-only update, and SHA-256 config change detection'

# A missing/non-executable production multiplexer must not drift to richer host
# sha256sum.  The test-only require flag gives the isolated prefix /opt rules.
"$MOCK_NFQWS_SERVICE" stop >/dev/null
: > "$MOCK_CALLS"
printf '0\n' > "$MOCK_START_ENABLED"
printf '2\n' > "$PREFIX/var/lib/nfqws2-watchdog/consecutive_failures"
date '+%s' > "$PREFIX/var/lib/nfqws2-watchdog/last_restart_epoch"
printf '0\n' > "$PREFIX/var/lib/nfqws2-watchdog/last_update_epoch"
mv "$PREFIX/bin/busybox" "$PREFIX/bin/busybox.disabled"
WATCHDOG_REQUIRE_BUSYBOX=1 WATCHDOG_PREFIX="$PREFIX" \
    "$WATCHDOG" once >/dev/null 2>&1 || true
mv "$PREFIX/bin/busybox.disabled" "$PREFIX/bin/busybox"
grep -F 'action=upgrade result=skipped reason=config-checksum-unavailable' \
    "$PREFIX/var/log/nfqws2-watchdog.log" >/dev/null \
    || fail 'missing production BusyBox did not stop targeted upgrade before opkg update'
if grep -Fx 'update' "$MOCK_CALLS" >/dev/null \
    || grep -Fx 'upgrade nfqws2-keenetic' "$MOCK_CALLS" >/dev/null; then
    fail 'missing production BusyBox allowed opkg mutation'
fi
[ ! -e "$MOCK_UNQUALIFIED_SHA256_MARKER" ] \
    || fail 'missing production BusyBox fell back to unqualified sha256sum'
printf '%s\n' 'ok - watchdog fails closed when the production BusyBox multiplexer is absent'

# If sha256sum works but the BusyBox dd applet fails, backup creation must stop
# before package installation and must not try an unqualified dd.
: > "$MOCK_CALLS"
printf '2\n' > "$PREFIX/var/lib/nfqws2-watchdog/consecutive_failures"
date '+%s' > "$PREFIX/var/lib/nfqws2-watchdog/last_restart_epoch"
printf '0\n' > "$PREFIX/var/lib/nfqws2-watchdog/last_update_epoch"
MOCK_BUSYBOX_FAIL_APPLET=dd
export MOCK_BUSYBOX_FAIL_APPLET
WATCHDOG_PREFIX="$PREFIX" "$WATCHDOG" once >/dev/null 2>&1 || true
unset MOCK_BUSYBOX_FAIL_APPLET
grep -F 'action=upgrade result=skipped reason=backup-failed' \
    "$PREFIX/var/log/nfqws2-watchdog.log" >/dev/null \
    || fail 'failed BusyBox dd did not stop targeted upgrade at backup'
if grep -Fx 'upgrade nfqws2-keenetic' "$MOCK_CALLS" >/dev/null; then
    fail 'failed BusyBox dd allowed package mutation'
fi
[ ! -e "$MOCK_UNQUALIFIED_DD_MARKER" ] \
    || fail 'failed BusyBox dd fell back to unqualified dd'
printf '1\n' > "$MOCK_START_ENABLED"
"$MOCK_NFQWS_SERVICE" start >/dev/null
printf '%s\n' 'ok - watchdog backup fails closed on a missing BusyBox dd applet'

# Match the observed router order of magnitude instead of proving the positive
# path only with a toy one-line list.  The complete whitelisted source set is
# kept near 56 KiB and must fit with 10,280 KiB free while preserving 8 MiB.
awk 'BEGIN { for (i=0; i<4400; i++) print "example.test" }' \
    > "$PREFIX/etc/nfqws2/lists/user.list"
RECOVERY_SOURCE_BYTES=0
for RECOVERY_SOURCE in "$PREFIX/etc/nfqws2/nfqws2.conf" \
    "$PREFIX/etc/nfqws2/lists/user.list" "$PREFIX/etc/nfqws2/lists/auto.list" \
    "$PREFIX/etc/nfqws2/lists/exclude.list" "$PREFIX/etc/nfqws2/lists/ipset.list" \
    "$PREFIX/etc/nfqws2/lists/ipset_exclude.list" "$PREFIX/etc/nfqws2-watchdog.conf"; do
    RECOVERY_SOURCE_SIZE=$(wc -c < "$RECOVERY_SOURCE")
    RECOVERY_SOURCE_BYTES=$((RECOVERY_SOURCE_BYTES + RECOVERY_SOURCE_SIZE))
done
[ "$RECOVERY_SOURCE_BYTES" -ge 56000 ] && [ "$RECOVERY_SOURCE_BYTES" -le 60000 ] \
    || fail "low-space fixture is not approximately 56 KiB: $RECOVERY_SOURCE_BYTES bytes"

SNAPSHOT=$PREFIX/var/backups/nfqws2-recovery/good-snapshot.tar.gz
mock_free_space 10280
MISSING_BUSYBOX_SNAPSHOT=$PREFIX/var/backups/nfqws2-recovery/missing-busybox.tar.gz
mv "$PREFIX/bin/busybox" "$PREFIX/bin/busybox.disabled"
if RECOVERY_REQUIRE_BUSYBOX=1 RECOVERY_PREFIX="$PREFIX" \
    "$RECOVERY" snapshot "$MISSING_BUSYBOX_SNAPSHOT" >/dev/null 2>&1; then
    fail 'recovery accepted a missing required BusyBox multiplexer'
fi
mv "$PREFIX/bin/busybox.disabled" "$PREFIX/bin/busybox"
[ ! -e "$MISSING_BUSYBOX_SNAPSHOT" ] \
    && [ ! -e "$MISSING_BUSYBOX_SNAPSHOT.sha256" ] \
    || fail 'missing BusyBox recovery failure left a publishable partial snapshot'
[ ! -e "$MOCK_UNQUALIFIED_DD_MARKER" ] \
    && [ ! -e "$MOCK_UNQUALIFIED_SHA256_MARKER" ] \
    && [ ! -e "$MOCK_UNQUALIFIED_TAR_MARKER" ] \
    || fail 'recovery fell back to an unqualified host applet without BusyBox'
RECOVERY_PREFIX="$PREFIX" "$RECOVERY" snapshot "$SNAPSHOT" >/dev/null
VERIFY_OUTPUT=$(RECOVERY_PREFIX="$PREFIX" "$RECOVERY" verify "$SNAPSHOT")
clear_mock_free_space
assert_contains 'verify=ok' "$VERIFY_OUTPUT"
assert_contains 'checksum=verified' "$VERIFY_OUTPUT"
[ ! -e "$MOCK_UNQUALIFIED_TAR_MARKER" ] \
    || fail 'recovery called incompatible unqualified tar'
case "$(uname -s 2>/dev/null || printf unknown)" in
    MINGW*|MSYS*) : ;;
    *) [ "$(stat -c '%a' "$SNAPSHOT.sha256")" = 600 ] \
        || fail 'snapshot checksum sidecar is not private mode 0600' ;;
esac
tar -tzf "$SNAPSHOT" | grep -F './nfqws2/lists/ipset_exclude.list' >/dev/null \
    || fail 'snapshot missed ipset_exclude.list'
if tar -tzf "$SNAPSHOT" | grep -F 'secret.key' >/dev/null; then
    fail 'snapshot included a non-whitelisted file'
fi
printf '%s\n' 'ok - recovery requires BusyBox in production and a small snapshot fits above the 8 MiB floor'

LOW_SPACE_OUTPUT=$PREFIX/var/backups/nfqws2-recovery/insufficient-space.tar.gz
mock_free_space 8200
if RECOVERY_PREFIX="$PREFIX" "$RECOVERY" snapshot "$LOW_SPACE_OUTPUT" >/dev/null 2>&1; then
    fail 'snapshot crossed the protected 8 MiB free-space floor'
fi
clear_mock_free_space
[ ! -e "$LOW_SPACE_OUTPUT" ] && [ ! -e "$LOW_SPACE_OUTPUT.sha256" ] \
    || fail 'failed low-space snapshot left a publishable partial output'
printf '%s\n' 'ok - insufficient snapshot headroom fails without partial output'

SPACE_STAGE=$TEST_ROOT/space-stage
mkdir -p "$SPACE_STAGE/nfqws2/lists"
{
    printf 'schema=1\n'
    printf 'scope=nfqws2-config-only\n'
} > "$SPACE_STAGE/manifest.txt"
printf 'NFQUEUE_NUM=300\n' > "$SPACE_STAGE/nfqws2/nfqws2.conf"
dd if=/dev/zero of="$SPACE_STAGE/nfqws2/lists/user.list" \
    bs=1048576 count=3 >/dev/null 2>&1
SPACE_ARCHIVE=$TEST_ROOT/valid-but-no-headroom.tar.gz
tar -czf "$SPACE_ARCHIVE" -C "$SPACE_STAGE" .
mock_free_space 10280
if RECOVERY_PREFIX="$PREFIX" "$RECOVERY" verify "$SPACE_ARCHIVE" >/dev/null 2>&1; then
    fail 'valid large archive was accepted without enough protected work space'
fi
clear_mock_free_space
if find "$PREFIX/var/lib/nfqws2-watchdog/recovery-work" -mindepth 1 -print | grep -q .; then
    fail 'bounded low-space archive failure left recovery work behind'
fi
printf '%s\n' 'ok - untrusted archive stream is clamped to live safe headroom'

ABSENT_CHECKSUM_SNAPSHOT=$PREFIX/var/backups/nfqws2-recovery/legacy-no-sidecar.tar.gz
cp "$SNAPSHOT" "$ABSENT_CHECKSUM_SNAPSHOT"
ABSENT_VERIFY_OUTPUT=$(RECOVERY_PREFIX="$PREFIX" "$RECOVERY" verify "$ABSENT_CHECKSUM_SNAPSHOT")
assert_contains 'checksum=absent' "$ABSENT_VERIFY_OUTPUT"
TAMPERED_SNAPSHOT=$PREFIX/var/backups/nfqws2-recovery/tampered.tar.gz
cp "$SNAPSHOT" "$TAMPERED_SNAPSHOT"
TAMPERED_HASH=$(sha256sum "$TAMPERED_SNAPSHOT" | awk '{print $1}')
printf '%s  %s\n' "$TAMPERED_HASH" "${TAMPERED_SNAPSHOT##*/}" > "$TAMPERED_SNAPSHOT.sha256"
printf 'tamper\n' >> "$TAMPERED_SNAPSHOT"
if RECOVERY_PREFIX="$PREFIX" "$RECOVERY" verify "$TAMPERED_SNAPSHOT" >/dev/null 2>&1; then
    fail 'snapshot with a mismatched adjacent SHA-256 was accepted'
fi
printf '%s\n' 'ok - adjacent checksum is verified and legacy absence is explicit'

if RECOVERY_PREFIX="$PREFIX" "$RECOVERY" snapshot \
    "$TEST_ROOT/outside-backup-dir.tar.gz" >/dev/null 2>&1; then
    fail 'snapshot output outside the private backup directory was accepted'
fi
printf '%s\n' 'ok - snapshot output is confined to the private backup directory'

BAD_STAGE=$TEST_ROOT/bad-stage
mkdir -p "$BAD_STAGE/nfqws2"
printf 'schema=1\n' > "$BAD_STAGE/manifest.txt"
printf 'NFQUEUE_NUM=300\n' > "$BAD_STAGE/nfqws2/nfqws2.conf"
printf 'bad\n' > "$BAD_STAGE/nfqws2/secret.conf"
tar -czf "$TEST_ROOT/bad-snapshot.tar.gz" -C "$BAD_STAGE" .
if RECOVERY_PREFIX="$PREFIX" "$RECOVERY" verify "$TEST_ROOT/bad-snapshot.tar.gz" >/dev/null 2>&1; then
    fail 'unsafe archive layout was accepted'
fi
printf '%s\n' 'ok - unsafe recovery archive rejected'

CONFIG_CODE_STAGE=$TEST_ROOT/config-code-stage
mkdir -p "$CONFIG_CODE_STAGE/nfqws2" "$CONFIG_CODE_STAGE/watchdog"
{
    printf 'schema=1\n'
    printf 'scope=nfqws2-config-only\n'
} > "$CONFIG_CODE_STAGE/manifest.txt"
printf 'NFQUEUE_NUM=300\n' > "$CONFIG_CODE_STAGE/nfqws2/nfqws2.conf"
{
    printf 'AUTO_UPGRADE=1\n'
    printf 'OPKG_BIN=/tmp/not-allowed\n'
} > "$CONFIG_CODE_STAGE/watchdog/nfqws2-watchdog.conf"
tar -czf "$TEST_ROOT/config-code-snapshot.tar.gz" -C "$CONFIG_CODE_STAGE" .
if RECOVERY_PREFIX="$PREFIX" "$RECOVERY" verify \
    "$TEST_ROOT/config-code-snapshot.tar.gz" >/dev/null 2>&1; then
    fail 'watchdog config with non-whitelisted keys was accepted'
fi
printf '%s\n' 'ok - restored watchdog config enforces a strict data schema'

OVERSIZE_STAGE=$TEST_ROOT/oversize-stage
mkdir -p "$OVERSIZE_STAGE/nfqws2"
{
    printf 'schema=1\n'
    printf 'scope=nfqws2-config-only\n'
} > "$OVERSIZE_STAGE/manifest.txt"
dd if=/dev/zero of="$OVERSIZE_STAGE/nfqws2/nfqws2.conf" \
    bs=1048577 count=1 >/dev/null 2>&1
tar -czf "$TEST_ROOT/oversize-snapshot.tar.gz" -C "$OVERSIZE_STAGE" .
if RECOVERY_PREFIX="$PREFIX" "$RECOVERY" verify \
    "$TEST_ROOT/oversize-snapshot.tar.gz" >/dev/null 2>&1; then
    fail 'oversized archive member was accepted'
fi
printf '%s\n' 'ok - archive member extraction is bounded'

LOCK_FILE=$PREFIX/var/run/nfqws2-recovery.flock
LOCK_READY=$TEST_ROOT/recovery-lock-ready
(
    exec 7>>"$LOCK_FILE"
    "$PREFIX/bin/flock" -n 7 || exit 1
    : > "$LOCK_READY"
    sleep 5
) &
LOCK_HOLDER_PID=$!
for LOCK_WAIT in 1 2 3 4 5; do
    [ ! -e "$LOCK_READY" ] || break
    sleep 1
done
[ -e "$LOCK_READY" ] || fail 'test could not acquire the recovery flock'
LOCK_OUTPUT=$(RECOVERY_PREFIX="$PREFIX" "$RECOVERY" verify "$SNAPSHOT" 2>&1 || true)
assert_contains 'recovery=busy' "$LOCK_OUTPUT"
wait "$LOCK_HOLDER_PID"
RECOVERY_PREFIX="$PREFIX" "$RECOVERY" verify "$SNAPSHOT" >/dev/null
printf '%s\n' 'ok - kernel-style recovery flock blocks only while held'

SYMLINK_STAGE=$TEST_ROOT/symlink-stage
mkdir -p "$SYMLINK_STAGE/nfqws2/lists"
{
    printf 'schema=1\n'
    printf 'scope=nfqws2-config-only\n'
} > "$SYMLINK_STAGE/manifest.txt"
printf 'sentinel\n' > "$TEST_ROOT/escape-target"
if ln -s "$TEST_ROOT/escape-target" "$SYMLINK_STAGE/nfqws2/nfqws2.conf" 2>/dev/null; then
    tar -czf "$TEST_ROOT/symlink-snapshot.tar.gz" -C "$SYMLINK_STAGE" .
    if tar -tvzf "$TEST_ROOT/symlink-snapshot.tar.gz" | grep '^l' >/dev/null 2>&1; then
        if RECOVERY_PREFIX="$PREFIX" "$RECOVERY" verify "$TEST_ROOT/symlink-snapshot.tar.gz" >/dev/null 2>&1; then
            fail 'symlink archive member was accepted as the required config'
        fi
        [ "$(cat "$TEST_ROOT/escape-target")" = sentinel ] || fail 'symlink archive changed an external target'
        printf '%s\n' 'ok - symlink archive cannot escape fixed staging'
    else
        printf '%s\n' 'skip - host tar stored the Windows link as a regular file; Linux CI covers link types'
    fi
else
    printf '%s\n' 'skip - host cannot create symlinks; Linux CI covers this case'
fi

MOCK_CHMOD_CALLS=$TEST_ROOT/chmod-calls.log
export MOCK_CHMOD_CALLS
: > "$MOCK_CHMOD_CALLS"
cat > "$PREFIX/bin/chmod" <<'MOCK_CHMOD'
#!/bin/sh
printf '%s\n' "$*" >> "$MOCK_CHMOD_CALLS"
if [ -n "${MOCK_CHMOD_SWAP_TARGET:-}" ] \
    && [ -n "${MOCK_CHMOD_SWAP_DIR:-}" ] \
    && [ -n "${MOCK_CHMOD_SWAP_MARKER:-}" ] \
    && [ ! -e "$MOCK_CHMOD_SWAP_MARKER" ]; then
    case ${2:-} in
        */.user.list.restore.*)
            : > "$MOCK_CHMOD_SWAP_MARKER"
            rm -f "$MOCK_CHMOD_SWAP_TARGET"
            if ! ln -s "$MOCK_CHMOD_SWAP_DIR" "$MOCK_CHMOD_SWAP_TARGET" 2>/dev/null; then
                mkdir "$MOCK_CHMOD_SWAP_TARGET"
            fi
            ;;
    esac
fi
exec /usr/bin/chmod "$@"
MOCK_CHMOD
/usr/bin/chmod 755 "$PREFIX/bin/chmod"

printf 'NFQUEUE_NUM=999\n' > "$PREFIX/etc/nfqws2/nfqws2.conf"
# Reproduce the field failure: nfqws2's package left its config directory with
# non-canonical metadata.  A trusted restore must secure that parent before the
# first atomic rename and keep the normalized metadata after commit.
CONFIG_DIR_ROOT_FIXTURE=0
if [ "$(id -u)" = 0 ]; then
    /usr/bin/chown 1001:1001 "$PREFIX/etc/nfqws2"
    CONFIG_DIR_ROOT_FIXTURE=1
fi
/usr/bin/chmod 751 "$PREFIX/etc/nfqws2"
CONFIG_DIR_CAPTURED_HOST_MODE=$(/usr/bin/stat -c '%a' "$PREFIX/etc/nfqws2")
# MSYS synthesizes directory mode from the process umask. Recovery runs with
# umask 077, so use the same view for the exact mode written to rollback state.
CONFIG_DIR_CAPTURED_MODE=$( (umask 077; /usr/bin/stat -c '%a' "$PREFIX/etc/nfqws2") )
: > "$MOCK_CALLS"
"$MOCK_NFQWS_SERVICE" stop >/dev/null
: > "$MOCK_CALLS"
printf 'running\n' > "$MOCK_WATCHDOG_STATE"
mock_free_space 10280
RECOVERY_PREFIX="$PREFIX" "$RECOVERY" restore "$SNAPSHOT" --yes >/dev/null
clear_mock_free_space
grep -F 'NFQUEUE_NUM=300' "$PREFIX/etc/nfqws2/nfqws2.conf" >/dev/null \
    || fail 'restore did not recover the main config'
grep -Fx 'watchdog stop' "$MOCK_CALLS" >/dev/null \
    || fail 'restore did not stop a running watchdog while nfqws was unhealthy'
grep -Fx 'watchdog start' "$MOCK_CALLS" >/dev/null \
    || fail 'restore did not return watchdog to its prior running state'
[ "$(cat "$MOCK_SERVICE_STATE")" = down ] \
    || fail 'restore started nfqws even though it was previously stopped'
[ "$(cat "$MOCK_WATCHDOG_STATE")" = running ] \
    || fail 'restore did not preserve watchdog daemon state'
grep -E '^600 .*/\.nfqws2\.conf\.restore\.[0-9]+$' "$MOCK_CHMOD_CALLS" >/dev/null \
    || fail 'restore did not assign mode 0600 to nfqws2.conf'
grep -E '^600 .*/\.auto\.list\.restore\.[0-9]+$' "$MOCK_CHMOD_CALLS" >/dev/null \
    || fail 'restore did not assign mode 0600 to auto.list'
grep -E '^440 .*/\.user\.list\.restore\.[0-9]+$' "$MOCK_CHMOD_CALLS" >/dev/null \
    || fail 'restore did not assign mode 0440 to static lists'
[ "$(/usr/bin/stat -c '%a' "$PREFIX/etc/nfqws2")" = 755 ] \
    || fail 'successful restore did not normalize the nfqws2 config directory mode'
grep -Fx "755 $PREFIX/etc/nfqws2" "$MOCK_CHMOD_CALLS" >/dev/null \
    || fail 'restore did not normalize the nfqws2 config directory before file replacement'
if [ "$CONFIG_DIR_ROOT_FIXTURE" -eq 1 ]; then
    [ "$(/usr/bin/stat -c '%u:%g' "$PREFIX/etc/nfqws2")" = 0:0 ] \
        || fail 'successful root restore did not normalize the nfqws2 config directory owner'
fi
find "$PREFIX/var/backups/nfqws2-recovery" -name '*.tar.gz' -type f | grep -q . \
    || fail 'restore did not create a pre-restore snapshot'
printf '%s\n' 'ok - low-space restore preserves rollback and independent daemon state'

# Swap a previously regular target after atomic_install_file's first type check
# but before its rename. On Linux this is a symlink-to-directory; hosts without
# symlink support use a directory and still exercise portable mv's dangerous
# "move inside destination directory and return success" behaviour.
MOCK_CHMOD_SWAP_TARGET=$PREFIX/etc/nfqws2/lists/user.list
MOCK_CHMOD_SWAP_DIR=$TEST_ROOT/hostile-mv-destination
MOCK_CHMOD_SWAP_MARKER=$TEST_ROOT/hostile-mv-swap-done
export MOCK_CHMOD_SWAP_TARGET MOCK_CHMOD_SWAP_DIR MOCK_CHMOD_SWAP_MARKER
mkdir -p "$MOCK_CHMOD_SWAP_DIR"
/usr/bin/chmod 600 "$MOCK_CHMOD_SWAP_TARGET"
printf 'before-hostile-swap\n' > "$MOCK_CHMOD_SWAP_TARGET"
if RECOVERY_PREFIX="$PREFIX" "$RECOVERY" restore "$SNAPSHOT" --yes >/dev/null 2>&1; then
    fail 'restore accepted a target swapped to a directory or symlink-to-directory'
fi
[ -e "$MOCK_CHMOD_SWAP_MARKER" ] || fail 'hostile target swap injection did not run'
if find "$MOCK_CHMOD_SWAP_DIR" -mindepth 1 -print | grep -q .; then
    fail 'atomic restore moved its temporary file inside a hostile directory'
fi
rm -rf "$MOCK_CHMOD_SWAP_TARGET"
unset MOCK_CHMOD_SWAP_TARGET MOCK_CHMOD_SWAP_DIR MOCK_CHMOD_SWAP_MARKER
rm -f "$PREFIX/bin/chmod"
printf 'NFQUEUE_NUM=300\n' > "$PREFIX/etc/nfqws2/nfqws2.conf"
mkdir -p "$PREFIX/etc/nfqws2/lists"
for LIST_NAME in user.list auto.list exclude.list ipset.list ipset_exclude.list; do
    /usr/bin/chmod 600 "$PREFIX/etc/nfqws2/lists/$LIST_NAME" 2>/dev/null || true
    printf 'restored-after-hostile-swap\n' > "$PREFIX/etc/nfqws2/lists/$LIST_NAME"
done
printf 'down\n' > "$MOCK_SERVICE_STATE"
printf 'running\n' > "$MOCK_WATCHDOG_STATE"
printf '%s\n' 'ok - atomic restore rejects a target raced to a directory or symlink'

# Restore the chmod logger for the remaining recovery tests.
cat > "$PREFIX/bin/chmod" <<'MOCK_CHMOD'
#!/bin/sh
printf '%s\n' "$*" >> "$MOCK_CHMOD_CALLS"
if [ -n "${MOCK_SPACE_CAP_MARKER:-}" ] \
    && [ -n "${MOCK_DF_CAP_FILE:-}" ] \
    && [ -n "${MOCK_DF_CAP_VALUE_KIB:-}" ] \
    && [ ! -e "$MOCK_SPACE_CAP_MARKER" ]; then
    case ${2:-} in
        */.nfqws2.conf.restore.*.tmp.*) ;;
        */.nfqws2.conf.restore.*)
            printf '%s\n' "$MOCK_DF_CAP_VALUE_KIB" > "$MOCK_DF_CAP_FILE" || exit 1
            : > "$MOCK_SPACE_CAP_MARKER" || exit 1
            ;;
    esac
fi
if [ -n "${MOCK_LIST_SWAP_TRIGGER:-}" ] \
    && [ -n "${MOCK_LIST_SWAP_SAVED:-}" ] \
    && [ -n "${MOCK_LIST_SWAP_EXTERNAL:-}" ] \
    && [ -n "${MOCK_LIST_SWAP_MARKER:-}" ] \
    && [ "${1:-}" = 755 ] && [ "${2:-}" = "$MOCK_LIST_SWAP_TRIGGER" ] \
    && [ ! -e "$MOCK_LIST_SWAP_MARKER" ]; then
    : > "$MOCK_LIST_SWAP_MARKER" || exit 1
    mv "$MOCK_LIST_SWAP_TRIGGER/lists" "$MOCK_LIST_SWAP_SAVED" || exit 1
    ln -s "$MOCK_LIST_SWAP_EXTERNAL" "$MOCK_LIST_SWAP_TRIGGER/lists" || exit 1
fi
exec /usr/bin/chmod "$@"
MOCK_CHMOD
/usr/bin/chmod 755 "$PREFIX/bin/chmod"

# Regression for the rollback-space invariant: the incoming set shrinks the
# first file and then expands a later file.  Without reserving the aggregate old
# set, the expansion is admitted, a subsequent failure can leave too little
# scratch to restore the earlier large file, and cleanup becomes fatal.  The
# fixed implementation rejects the unsafe expansion after the first harmless
# write and successfully rolls that write back.
EXPANSION_STAGE=$TEST_ROOT/rollback-expansion-stage
mkdir -p "$EXPANSION_STAGE/nfqws2/lists"
{
    printf 'schema=1\n'
    printf 'scope=nfqws2-config-only\n'
} > "$EXPANSION_STAGE/manifest.txt"
printf 'NFQUEUE_NUM=300\n' > "$EXPANSION_STAGE/nfqws2/nfqws2.conf"
awk 'BEGIN { for (i=0; i<100000; i++) print "expand.test" }' \
    > "$EXPANSION_STAGE/nfqws2/lists/user.list"
printf 'new-auto\n' > "$EXPANSION_STAGE/nfqws2/lists/auto.list"
EXPANSION_SNAPSHOT=$TEST_ROOT/rollback-expansion.tar.gz
tar -czf "$EXPANSION_SNAPSHOT" -C "$EXPANSION_STAGE" .
{
    printf 'NFQUEUE_NUM=999\n'
    awk 'BEGIN { for (i=0; i<22000; i++) print "# old-config-padding" }'
} > "$PREFIX/etc/nfqws2/nfqws2.conf"
printf 'old-user-must-survive\n' > "$PREFIX/etc/nfqws2/lists/user.list"
printf 'old-auto-must-survive\n' > "$PREFIX/etc/nfqws2/lists/auto.list"
printf 'up\n' > "$MOCK_SERVICE_STATE"
: > "$MOCK_CHMOD_CALLS"
EXPANSION_ORIGINAL_HASHES=$TEST_ROOT/rollback-expansion-original.sha256
: > "$EXPANSION_ORIGINAL_HASHES"
EXPANSION_OLD_TOTAL_BYTES=0
for EXPANSION_OLD_PATH in "$PREFIX/etc/nfqws2/nfqws2.conf" \
    "$PREFIX/etc/nfqws2/lists/user.list" "$PREFIX/etc/nfqws2/lists/auto.list" \
    "$PREFIX/etc/nfqws2/lists/exclude.list" "$PREFIX/etc/nfqws2/lists/ipset.list" \
    "$PREFIX/etc/nfqws2/lists/ipset_exclude.list" "$PREFIX/etc/nfqws2-watchdog.conf"; do
    sha256sum "$EXPANSION_OLD_PATH" >> "$EXPANSION_ORIGINAL_HASHES"
    EXPANSION_OLD_SIZE=$(wc -c < "$EXPANSION_OLD_PATH")
    EXPANSION_OLD_TOTAL_BYTES=$((EXPANSION_OLD_TOTAL_BYTES + EXPANSION_OLD_SIZE))
done
EXPANSION_NEW_USER_BYTES=$(wc -c < "$EXPANSION_STAGE/nfqws2/lists/user.list")
EXPANSION_NO_RESERVE_KIB=$(((EXPANSION_NEW_USER_BYTES + 65536 + 1023) / 1024))
EXPANSION_WITH_RESERVE_KIB=$(((EXPANSION_NEW_USER_BYTES + 65536 \
    + EXPANSION_OLD_TOTAL_BYTES + 524288 + 1023) / 1024))
EXPANSION_CAP_EXTRA_KIB=$((EXPANSION_NO_RESERVE_KIB + 64))
[ "$EXPANSION_CAP_EXTRA_KIB" -lt "$EXPANSION_WITH_RESERVE_KIB" ] \
    || fail 'size-expanding fixture did not create a reserve-sensitive gap'
EXPANSION_OLD_CONFIG_BYTES=$(wc -c < "$PREFIX/etc/nfqws2/nfqws2.conf")
EXPANSION_ROLLBACK_CONFIG_KIB=$(((EXPANSION_OLD_CONFIG_BYTES + 65536 + 1023) / 1024))
[ "$EXPANSION_CAP_EXTRA_KIB" -ge "$EXPANSION_ROLLBACK_CONFIG_KIB" ] \
    || fail 'size-expanding cap cannot fund the required config rollback'

MOCK_SPACE_CAP_MARKER=$TEST_ROOT/rollback-space-cap-injected
MOCK_DF_CAP_FILE=$TEST_ROOT/rollback-space-cap-kib
MOCK_DF_CAP_VALUE_KIB=$((8192 + EXPANSION_CAP_EXTRA_KIB))
export MOCK_SPACE_CAP_MARKER MOCK_DF_CAP_FILE MOCK_DF_CAP_VALUE_KIB
mock_free_space 20000
if EXPANSION_OUTPUT=$(RECOVERY_PREFIX="$PREFIX" "$RECOVERY" \
    restore "$EXPANSION_SNAPSHOT" --yes 2>&1); then
    EXPANSION_RESULT=0
else
    EXPANSION_RESULT=$?
fi
clear_mock_free_space
unset MOCK_SPACE_CAP_MARKER MOCK_DF_CAP_VALUE_KIB
[ "$EXPANSION_RESULT" -ne 0 ] \
    || fail 'unsafe low-space size expansion unexpectedly succeeded'
[ -e "$TEST_ROOT/rollback-space-cap-injected" ] \
    || fail 'size-expanding fixture did not inject the cap after first forward config write'
case "$EXPANSION_OUTPUT" in
    *'restore=fatal'*) fail 'size-expanding restore exhausted its rollback headroom' ;;
esac
sha256sum -c "$EXPANSION_ORIGINAL_HASHES" >/dev/null 2>&1 \
    || fail 'size-expanding failure did not restore byte-identical originals'
EXPANSION_CONFIG_RESTORES=$(grep -Ec '^600 .*/\.nfqws2\.conf\.restore\.[0-9]+$' \
    "$MOCK_CHMOD_CALLS" || true)
[ "$EXPANSION_CONFIG_RESTORES" -ge 2 ] \
    || fail 'size-expanding fixture did not exercise forward-write then rollback'
[ "$(cat "$MOCK_SERVICE_STATE")" = up ] \
    || fail 'size-expanding failure did not restore service state'
printf '%s\n' 'ok - size-expanding restore preserves aggregate rollback headroom'

printf 'up\n' > "$MOCK_SERVICE_STATE"
printf 'NFQUEUE_NUM=999\n' > "$PREFIX/etc/nfqws2/nfqws2.conf"
printf 'pre-restore-value\n' > "$PREFIX/etc/nfqws2/lists/auto.list"
/usr/bin/chmod 751 "$PREFIX/etc/nfqws2"
if [ "$CONFIG_DIR_ROOT_FIXTURE" -eq 1 ]; then
    /usr/bin/chown 1001:1001 "$PREFIX/etc/nfqws2"
fi
: > "$MOCK_CHMOD_CALLS"
MOCK_DD_FAIL_FLAG=$TEST_ROOT/dd-failed-once
MOCK_BUSYBOX_DD_OVERRIDE=$PREFIX/bin/dd
MOCK_DD_FAIL_BASENAME=auto.list
export MOCK_DD_FAIL_FLAG MOCK_BUSYBOX_DD_OVERRIDE MOCK_DD_FAIL_BASENAME
cat > "$PREFIX/bin/dd" <<'MOCK_DD'
#!/bin/sh
for DD_ARG in "$@"; do
case "$DD_ARG" in
    of=*/."$MOCK_DD_FAIL_BASENAME".restore.*.tmp.*)
        if [ ! -e "$MOCK_DD_FAIL_FLAG" ]; then
            : > "$MOCK_DD_FAIL_FLAG"
            exit 1
        fi
        ;;
esac
done
exec /usr/bin/dd "$@"
MOCK_DD
chmod 755 "$PREFIX/bin/dd"
if MID_RESTORE_OUTPUT=$(RECOVERY_PREFIX="$PREFIX" "$RECOVERY" \
    restore "$SNAPSHOT" --yes 2>&1); then
    fail 'injected mid-restore copy failure unexpectedly succeeded'
fi
case "$MID_RESTORE_OUTPUT" in
    *'restore=fatal'*) fail "mid-restore rollback became fatal: $MID_RESTORE_OUTPUT" ;;
esac
grep -F 'NFQUEUE_NUM=999' "$PREFIX/etc/nfqws2/nfqws2.conf" >/dev/null \
    || fail 'failed restore did not roll back the previous main config'
grep -F 'pre-restore-value' "$PREFIX/etc/nfqws2/lists/auto.list" >/dev/null \
    || fail 'failed restore did not roll back the previous list'
[ "$(/usr/bin/stat -c '%a' "$PREFIX/etc/nfqws2")" = "$CONFIG_DIR_CAPTURED_HOST_MODE" ] \
    || fail 'failed restore did not restore the original config directory mode'
if [ "$CONFIG_DIR_ROOT_FIXTURE" -eq 1 ]; then
    [ "$(/usr/bin/stat -c '%u:%g' "$PREFIX/etc/nfqws2")" = 1001:1001 ] \
        || fail 'failed root restore did not restore the original config directory owner'
fi
ROLLBACK_DIR_NORMALIZE_LINE=$(awk -v wanted="755 $PREFIX/etc/nfqws2" \
    '$0 == wanted { print NR; exit }' "$MOCK_CHMOD_CALLS")
ROLLBACK_DIR_NORMALIZE_COUNT=$(grep -Fxc "755 $PREFIX/etc/nfqws2" \
    "$MOCK_CHMOD_CALLS" || true)
ROLLBACK_DIR_NORMALIZE_EXPECTED=2
[ "$ROLLBACK_DIR_NORMALIZE_COUNT" -ge "$ROLLBACK_DIR_NORMALIZE_EXPECTED" ] \
    || fail "rollback did not re-normalize the config directory before child restoration count=$ROLLBACK_DIR_NORMALIZE_COUNT expected=$ROLLBACK_DIR_NORMALIZE_EXPECTED mode=$CONFIG_DIR_CAPTURED_MODE"
ROLLBACK_DIR_RESTORE_LINE=$(awk -v wanted="$CONFIG_DIR_CAPTURED_MODE $PREFIX/etc/nfqws2" \
    '$0 == wanted { line=NR } END { print line }' "$MOCK_CHMOD_CALLS")
ROLLBACK_LIST_RESTORE_LINE=$(awk -v wanted="750 $PREFIX/etc/nfqws2/lists" \
    '$0 == wanted { line=NR } END { print line }' "$MOCK_CHMOD_CALLS")
ROLLBACK_LAST_CHILD_LINE=$(awk '
    $0 ~ /\/\.(nfqws2\.conf|user\.list|auto\.list|exclude\.list|ipset\.list|ipset_exclude\.list|nfqws2-watchdog\.conf)\.restore\.[0-9]+$/ { line=NR }
    END { print line }
' "$MOCK_CHMOD_CALLS")
case "$ROLLBACK_DIR_NORMALIZE_LINE:$ROLLBACK_DIR_RESTORE_LINE" in
    *[!0-9:]*|:*|*:)
        fail 'rollback did not record config directory normalization and metadata restore'
        ;;
esac
[ "$ROLLBACK_DIR_RESTORE_LINE" -gt "$ROLLBACK_DIR_NORMALIZE_LINE" ] \
    || fail 'rollback restored config directory metadata before child paths'
case "$ROLLBACK_LIST_RESTORE_LINE:$ROLLBACK_LAST_CHILD_LINE" in
    *[!0-9:]*|:*|*:)
        fail 'rollback did not record child and list-directory restoration order'
        ;;
esac
[ "$ROLLBACK_DIR_RESTORE_LINE" -gt "$ROLLBACK_LAST_CHILD_LINE" ] \
    && [ "$ROLLBACK_DIR_RESTORE_LINE" -gt "$ROLLBACK_LIST_RESTORE_LINE" ] \
    || {
        ROLLBACK_DIR_CALLS=$(grep -n -F "$PREFIX/etc/nfqws2" \
            "$MOCK_CHMOD_CALLS" | tail -n 20 || true)
        fail "rollback did not restore config directory metadata last dir=$ROLLBACK_DIR_RESTORE_LINE child=$ROLLBACK_LAST_CHILD_LINE lists=$ROLLBACK_LIST_RESTORE_LINE mode=$CONFIG_DIR_CAPTURED_MODE calls=$ROLLBACK_DIR_CALLS"
    }
if [ "$(cat "$MOCK_SERVICE_STATE")" != up ]; then
    printf '%s\n' 'debug: service calls' >&2
    cat "$MOCK_CALLS" >&2
    printf '%s\n' 'debug: list modes' >&2
    stat -c '%a %n' "$PREFIX/etc/nfqws2/lists"/*.list >&2 || true
    printf '%s\n' 'debug: chmod calls' >&2
    cat "$MOCK_CHMOD_CALLS" >&2
    fail 'failed restore did not restore service state'
fi

# A failure while copying the very first prepared file occurs after directory
# normalization but before the first rename. It must still restore all original
# bytes, parent metadata, and service state without escalating to fatal.
FIRST_COPY_HASHES=$TEST_ROOT/first-copy-original.sha256
: > "$FIRST_COPY_HASHES"
for FIRST_COPY_PATH in "$PREFIX/etc/nfqws2/nfqws2.conf" \
    "$PREFIX/etc/nfqws2/lists/user.list" "$PREFIX/etc/nfqws2/lists/auto.list" \
    "$PREFIX/etc/nfqws2/lists/exclude.list" "$PREFIX/etc/nfqws2/lists/ipset.list" \
    "$PREFIX/etc/nfqws2/lists/ipset_exclude.list" "$PREFIX/etc/nfqws2-watchdog.conf"; do
    sha256sum "$FIRST_COPY_PATH" >> "$FIRST_COPY_HASHES"
done
MOCK_DD_FAIL_BASENAME=nfqws2.conf
export MOCK_DD_FAIL_BASENAME
rm -f "$MOCK_DD_FAIL_FLAG"
if FIRST_COPY_OUTPUT=$(RECOVERY_PREFIX="$PREFIX" "$RECOVERY" \
    restore "$SNAPSHOT" --yes 2>&1); then
    fail 'injected first-copy failure unexpectedly succeeded'
fi
case "$FIRST_COPY_OUTPUT" in
    *'restore=fatal'*) fail "first-copy rollback became fatal: $FIRST_COPY_OUTPUT" ;;
esac
sha256sum -c "$FIRST_COPY_HASHES" >/dev/null 2>&1 \
    || fail 'first-copy failure did not preserve byte-identical originals'
[ "$(/usr/bin/stat -c '%a' "$PREFIX/etc/nfqws2")" = "$CONFIG_DIR_CAPTURED_HOST_MODE" ] \
    || fail 'first-copy failure did not restore config directory metadata'
if [ "$CONFIG_DIR_ROOT_FIXTURE" -eq 1 ]; then
    [ "$(/usr/bin/stat -c '%u:%g' "$PREFIX/etc/nfqws2")" = 1001:1001 ] \
        || fail 'first-copy root rollback did not restore config directory owner'
fi
[ "$(cat "$MOCK_SERVICE_STATE")" = up ] \
    || fail 'first-copy failure did not restore service state'

# If the whole managed directory was absent before a failed restore, rollback
# must remove the directories it created instead of leaving an empty mutation.
"$MOCK_NFQWS_SERVICE" stop >/dev/null
ABSENT_DIR_ORIGINAL=$TEST_ROOT/nfqws2-before-absent-rollback
mv "$PREFIX/etc/nfqws2" "$ABSENT_DIR_ORIGINAL"
MOCK_DD_FAIL_BASENAME=auto.list
export MOCK_DD_FAIL_BASENAME
rm -f "$MOCK_DD_FAIL_FLAG"
if RECOVERY_PREFIX="$PREFIX" "$RECOVERY" restore "$SNAPSHOT" --yes >/dev/null 2>&1; then
    fail 'injected absent-directory restore failure unexpectedly succeeded'
fi
[ ! -e "$PREFIX/etc/nfqws2" ] && [ ! -L "$PREFIX/etc/nfqws2" ] \
    || fail 'rollback left a config directory that was originally absent'
mv "$ABSENT_DIR_ORIGINAL" "$PREFIX/etc/nfqws2"
if [ "$CONFIG_DIR_ROOT_FIXTURE" -eq 1 ]; then
    /usr/bin/chown 0:0 "$PREFIX/etc/nfqws2"
fi
/usr/bin/chmod 755 "$PREFIX/etc/nfqws2"
rm -f "$PREFIX/bin/dd"
unset MOCK_BUSYBOX_DD_OVERRIDE MOCK_DD_FAIL_BASENAME

# Race the managed list directory itself to an external symlink after rollback
# capture. Parent normalization must fail closed: no absent-file removal may
# traverse the link, services remain stopped, and the private work dir survives.
HOSTILE_LIST_PROBE=$TEST_ROOT/hostile-list-probe
if ln -s "$TEST_ROOT" "$HOSTILE_LIST_PROBE" 2>/dev/null; then
    rm -f "$HOSTILE_LIST_PROBE"
    MOCK_LIST_SWAP_TRIGGER=$PREFIX/etc/nfqws2
    MOCK_LIST_SWAP_SAVED=$TEST_ROOT/hostile-list-original
    MOCK_LIST_SWAP_EXTERNAL=$TEST_ROOT/hostile-list-external
    MOCK_LIST_SWAP_MARKER=$TEST_ROOT/hostile-list-swapped
    export MOCK_LIST_SWAP_TRIGGER MOCK_LIST_SWAP_SAVED \
        MOCK_LIST_SWAP_EXTERNAL MOCK_LIST_SWAP_MARKER
    mkdir "$MOCK_LIST_SWAP_EXTERNAL"
    printf 'external-sentinel\n' > "$MOCK_LIST_SWAP_EXTERNAL/sentinel"
    "$MOCK_NFQWS_SERVICE" start >/dev/null
    printf 'running\n' > "$MOCK_WATCHDOG_STATE"
    if HOSTILE_LIST_OUTPUT=$(RECOVERY_PREFIX="$PREFIX" "$RECOVERY" \
        restore "$SNAPSHOT" --yes 2>&1); then
        fail 'restore accepted a config-time list-directory symlink swap'
    fi
    assert_contains 'restore=fatal reason=rollback-incomplete services=stopped' \
        "$HOSTILE_LIST_OUTPUT"
    HOSTILE_LIST_WORK=$(printf '%s\n' "$HOSTILE_LIST_OUTPUT" | awk -F'work=' \
        '/restore=fatal reason=rollback-incomplete services=stopped work=/ { print $2; exit }')
    case "$HOSTILE_LIST_WORK" in
        "$PREFIX/var/lib/nfqws2-watchdog/recovery-work"/nfqws2-recovery.*) ;;
        *) fail 'fatal parent normalization output did not identify a confined work directory' ;;
    esac
    [ -d "$HOSTILE_LIST_WORK" ] && [ ! -L "$HOSTILE_LIST_WORK" ] \
        || fail 'fatal parent normalization failure did not preserve its private work directory'
    [ -e "$MOCK_LIST_SWAP_MARKER" ] || fail 'hostile list-directory swap did not run'
    [ "$(cat "$MOCK_LIST_SWAP_EXTERNAL/sentinel")" = external-sentinel ] \
        || fail 'rollback traversed the hostile list-directory symlink'
    [ "$(find "$MOCK_LIST_SWAP_EXTERNAL" -mindepth 1 -maxdepth 1 -type f | wc -l)" -eq 1 ] \
        || fail 'rollback created or removed files through the hostile list-directory symlink'
    [ "$(cat "$MOCK_SERVICE_STATE")" = down ] \
        && [ "$(cat "$MOCK_WATCHDOG_STATE")" = stopped ] \
        || fail 'fatal parent normalization failure did not leave services stopped'
    rm -f "$PREFIX/etc/nfqws2/lists"
    mv "$MOCK_LIST_SWAP_SAVED" "$PREFIX/etc/nfqws2/lists"
    unset MOCK_LIST_SWAP_TRIGGER MOCK_LIST_SWAP_SAVED \
        MOCK_LIST_SWAP_EXTERNAL MOCK_LIST_SWAP_MARKER
    "$MOCK_NFQWS_SERVICE" start >/dev/null
    printf 'running\n' > "$MOCK_WATCHDOG_STATE"
    printf '%s\n' 'ok - hostile list-directory swap fails closed without external traversal'
else
    printf '%s\n' 'skip - host cannot create symlinks; Linux CI covers parent-swap rollback gating'
fi
printf '%s\n' 'ok - mid-restore failure rolls back files, parent metadata, absence, and service state'

ABSENCE_STAGE=$TEST_ROOT/absence-stage
mkdir -p "$ABSENCE_STAGE/nfqws2/lists"
{
    printf 'schema=1\n'
    printf 'scope=nfqws2-config-only\n'
} > "$ABSENCE_STAGE/manifest.txt"
printf 'NFQUEUE_NUM=300\n' > "$ABSENCE_STAGE/nfqws2/nfqws2.conf"
ABSENCE_SNAPSHOT=$PREFIX/var/backups/nfqws2-recovery/absence-snapshot.tar.gz
tar -czf "$ABSENCE_SNAPSHOT" -C "$ABSENCE_STAGE" .
ABSENCE_HASH=$(sha256sum "$ABSENCE_SNAPSHOT" | awk '{print $1}')
printf '%s  %s\n' "$ABSENCE_HASH" "${ABSENCE_SNAPSHOT##*/}" > "$ABSENCE_SNAPSHOT.sha256"
for LIST_NAME in user.list auto.list exclude.list ipset.list ipset_exclude.list; do
    /usr/bin/chmod 600 "$PREFIX/etc/nfqws2/lists/$LIST_NAME" 2>/dev/null || true
    printf 'must-disappear\n' > "$PREFIX/etc/nfqws2/lists/$LIST_NAME"
done
printf 'AUTO_UPGRADE=0\n' > "$PREFIX/etc/nfqws2-watchdog.conf"
RECOVERY_PREFIX="$PREFIX" "$RECOVERY" restore "$ABSENCE_SNAPSHOT" --yes >/dev/null
for LIST_NAME in user.list auto.list exclude.list ipset.list ipset_exclude.list; do
    [ ! -e "$PREFIX/etc/nfqws2/lists/$LIST_NAME" ] \
        || fail "restore merged an optional file that was absent: $LIST_NAME"
done
[ ! -e "$PREFIX/etc/nfqws2-watchdog.conf" ] \
    || fail 'restore merged an absent watchdog config'
RECOVERY_PREFIX="$PREFIX" "$RECOVERY" restore "$SNAPSHOT" --yes >/dev/null
printf '%s\n' 'ok - restore applies optional-file absence instead of merging stale state'

# Exercise the real init script (not the recovery mock) against the isolated
# prefix. This covers PID-file repair, read-only status, duplicate exclusion,
# HUP handling, descriptor hygiene, and clean stop.
REAL_INIT=$PREFIX/etc/init.d/S52nfqws2-watchdog
cp "$WATCHDOG" "$PREFIX/sbin/nfqws2-watchdog"
cp "$PROJECT_ROOT/src/opt/etc/init.d/S52nfqws2-watchdog" "$REAL_INIT"
chmod 755 "$PREFIX/sbin/nfqws2-watchdog" "$REAL_INIT"
grep -F 'prefix_shell="$PREFIX/bin/sh"' "$REAL_INIT" >/dev/null \
    || fail 'real init does not accept the trusted Entware /opt/bin/sh argv identity'
rm -f "$PREFIX/var/run/nfqws2-watchdog.pid" \
    "$PREFIX/var/run/nfqws2-watchdog-daemon.owner"
if INIT_START_OUTPUT=$(WATCH_INTERVAL=60 WATCHDOG_PREFIX="$PREFIX" \
    FLOCK_BIN="$PREFIX/bin/flock" "$REAL_INIT" start 2>&1); then
    :
else
    INIT_START_RESULT=$?
    INIT_TRACE=$(WATCH_INTERVAL=60 WATCHDOG_PREFIX="$PREFIX" \
        FLOCK_BIN="$PREFIX/bin/flock" sh -x "$REAL_INIT" start 2>&1 || true)
    fail "real init start failed rc=$INIT_START_RESULT output=$INIT_START_OUTPUT trace=$INIT_TRACE"
fi
assert_contains 'nfqws2-watchdog started' "$INIT_START_OUTPUT"
INIT_READY=0
for INIT_WAIT in 1 2 3 4 5; do
    if WATCHDOG_PREFIX="$PREFIX" FLOCK_BIN="$PREFIX/bin/flock" \
        "$REAL_INIT" daemon-status >/dev/null 2>&1; then
        INIT_READY=1
        break
    fi
    sleep 1
done
[ "$INIT_READY" -eq 1 ] || fail 'real init daemon did not become ready'
INIT_PID=$(cat "$PREFIX/var/run/nfqws2-watchdog.pid")
REAL_WATCHDOG_PID=$INIT_PID
sleep 2
[ ! -e "/proc/$INIT_PID/fd/6" ] || fail 'start-lock fd 6 leaked into watchdog daemon'
[ ! -e "/proc/$INIT_PID/fd/9" ] || fail 'action-lock fd 9 leaked into idle watchdog daemon'

rm -f "$PREFIX/var/run/nfqws2-watchdog.pid"
WATCHDOG_PREFIX="$PREFIX" FLOCK_BIN="$PREFIX/bin/flock" \
    "$REAL_INIT" daemon-status >/dev/null
[ ! -e "$PREFIX/var/run/nfqws2-watchdog.pid" ] \
    || fail 'read-only daemon-status repaired the missing pidfile'
WATCHDOG_PREFIX="$PREFIX" FLOCK_BIN="$PREFIX/bin/flock" \
    "$REAL_INIT" start >/dev/null
REPAIRED_PID=$(cat "$PREFIX/var/run/nfqws2-watchdog.pid")
[ "$REPAIRED_PID" = "$INIT_PID" ] || fail 'start did not repair pidfile to the existing daemon'
WATCHDOG_PREFIX="$PREFIX" FLOCK_BIN="$PREFIX/bin/flock" \
    "$REAL_INIT" start >/dev/null
[ "$(cat "$PREFIX/var/run/nfqws2-watchdog.pid")" = "$INIT_PID" ] \
    || fail 'idempotent start changed the running daemon'

kill -HUP "$INIT_PID"
sleep 1
WATCHDOG_PREFIX="$PREFIX" FLOCK_BIN="$PREFIX/bin/flock" \
    "$REAL_INIT" daemon-status >/dev/null \
    || fail 'watchdog daemon died on HUP'
if WATCHDOG_PREFIX="$PREFIX" FLOCK_BIN="$PREFIX/bin/flock" WATCH_INTERVAL=60 \
    "$WATCHDOG" run >/dev/null 2>&1; then
    fail 'a second watchdog daemon acquired the daemon flock'
else
    DUPLICATE_RESULT=$?
    [ "$DUPLICATE_RESULT" -eq 2 ] || fail "duplicate daemon returned rc=$DUPLICATE_RESULT instead of 2"
fi
WATCHDOG_PREFIX="$PREFIX" FLOCK_BIN="$PREFIX/bin/flock" \
    "$REAL_INIT" stop >/dev/null
REAL_WATCHDOG_PID=
if WATCHDOG_PREFIX="$PREFIX" FLOCK_BIN="$PREFIX/bin/flock" \
    "$REAL_INIT" daemon-status >/dev/null 2>&1; then
    fail 'real init stop left the watchdog daemon running'
else
    STOPPED_RESULT=$?
    [ "$STOPPED_RESULT" -eq 1 ] || fail "stopped daemon status returned rc=$STOPPED_RESULT"
fi
[ ! -e "$MOCK_NOHUP_MARKER" ] \
    || fail 'real init lifecycle called unavailable nohup'
printf '%s\n' 'ok - real init lifecycle is HUP-safe without nohup, locked, idempotent, read-only on status, and descriptor-clean'

printf '%s\n' 'ALL TESTS PASSED'
