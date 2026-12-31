#!/bin/sh
# tests/virtual_session.sh — run a command inside an isolated headless mango session.
#
# Usage: tests/virtual_session.sh <command...>
#
# Isolation guarantees (never touches the primary mango session):
#   - Starts its own headless mango with a private XDG_RUNTIME_DIR (mktemp /tmp/darth-virt-*).
#   - Never inherits the host MANGO_INSTANCE_SIGNATURE: it is unset before launching
#     mango and any child. Once the private compositor is up, MANGO_INSTANCE_SIGNATURE
#     is pointed at the private $RT/mango-*.sock IPC socket (mmsg requires this path;
#     leaving the host value would make mmsg talk to the main session).
#   - Exports XDG_RUNTIME_DIR=$RT and WAYLAND_DISPLAY=<virtual socket> to the command.
#   - On exit (normal, error, or signal): kills the compositor, terminates any leftover
#     darth/mango/mmsg/grim/timeout still attached to this runtime dir, removes $RT.
#   - Exit status follows the wrapped command.
set -u
# shellcheck disable=SC3045
ulimit -c 0 2>/dev/null || true

if [ "$#" -eq 0 ]; then
    echo "usage: $0 <command...>" >&2
    exit 2
fi
if ! command -v mango >/dev/null 2>&1; then
    echo "virtual_session: FAIL: mango not found in PATH" >&2
    exit 2
fi

RT="$(mktemp -d /tmp/darth-virt-XXXXXX)" || { echo "virtual_session: FAIL: mktemp failed" >&2; exit 2; }
chmod 700 "$RT" || { rm -rf "$RT"; exit 2; }
CONF="$RT/mango.conf"
: > "$CONF"
LOGDIR="$RT/log"
mkdir -p "$LOGDIR"
MANGO_PID=""
CMD_PID=""
RT_OWNED=1

kill_tagged() {
    _sig="$1"
    for _p in /proc/[0-9]*; do
        [ -d "$_p" ] || continue
        _pid="${_p#/proc/}"
        [ "$_pid" = "$$" ] && continue
        _comm=""
        { read -r _comm < "$_p/comm"; } 2>/dev/null || true
        case "$_comm" in
            darth|mango|mmsg|grim|timeout|strace) ;;
            *) continue ;;
        esac
        [ -r "$_p/environ" ] || continue
        if tr '\0' '\n' < "$_p/environ" 2>/dev/null | grep -Fqx "XDG_RUNTIME_DIR=$RT"; then
            kill "-$_sig" "$_pid" 2>/dev/null || true
        fi
    done
}

cleanup() {
    if [ -n "$MANGO_PID" ]; then
        kill -TERM "$MANGO_PID" 2>/dev/null || true
    fi
    if [ -n "$CMD_PID" ]; then
        kill -TERM "$CMD_PID" 2>/dev/null || true
    fi
    kill_tagged 15
    _i=0
    while [ "$_i" -lt 10 ]; do
        _alive=0
        if [ -n "$MANGO_PID" ] && kill -0 "$MANGO_PID" 2>/dev/null; then
            _alive=1
        fi
        if [ -n "$CMD_PID" ] && kill -0 "$CMD_PID" 2>/dev/null; then
            _alive=1
        fi
        [ "$_alive" -eq 0 ] && break
        sleep 0.05
        _i=$((_i + 1))
    done
    if [ -n "$MANGO_PID" ]; then
        kill -KILL "$MANGO_PID" 2>/dev/null || true
        wait "$MANGO_PID" 2>/dev/null || true
        MANGO_PID=""
    fi
    if [ -n "$CMD_PID" ]; then
        kill -KILL "$CMD_PID" 2>/dev/null || true
        wait "$CMD_PID" 2>/dev/null || true
        CMD_PID=""
    fi
    kill_tagged 9
    if [ "$RT_OWNED" -eq 1 ] && [ -n "${RT:-}" ] && [ -d "$RT" ]; then
        case "$RT" in
            /tmp/darth-virt-*) rm -rf "$RT" ;;
        esac
    fi
}

finish() {
    _rc=$?
    cleanup
    exit "$_rc"
}
trap finish 0
trap 'exit 129' 1
trap 'exit 130' 2
trap 'exit 143' 15

# Drop any host compositor/display hints before spawning anything.
unset MANGO_INSTANCE_SIGNATURE
unset WAYLAND_SOCKET
unset WAYLAND_DISPLAY
export XDG_RUNTIME_DIR="$RT"

env -u MANGO_INSTANCE_SIGNATURE -u WAYLAND_SOCKET -u WAYLAND_DISPLAY XDG_RUNTIME_DIR="$RT" \
    WLR_BACKENDS=headless WLR_HEADLESS_OUTPUTS=1 WLR_RENDERER=pixman \
    mango -c "$CONF" >"$LOGDIR/mango.log" 2>&1 &
MANGO_PID=$!

sock=""
i=0
while [ "$i" -lt 40 ]; do
    for f in "$RT"/wayland-*; do
        [ -e "$f" ] || continue
        case "$f" in
            *.lock) continue ;;
        esac
        sock="$f"
        break
    done
    [ -n "$sock" ] && break
    if ! kill -0 "$MANGO_PID" 2>/dev/null; then
        break
    fi
    sleep 0.1
    i=$((i + 1))
done

if [ -z "$sock" ] || [ ! -S "$sock" ]; then
    echo "virtual_session: FAIL: headless mango did not create a Wayland socket within 4s" >&2
    tail -n 20 "$LOGDIR/mango.log" >&2 2>/dev/null || true
    exit 1
fi

# mmsg needs MANGO_INSTANCE_SIGNATURE set to the compositor IPC socket path.
# Point it only at the private socket inside $RT; never leave a host path.
mango_sock=""
i=0
while [ "$i" -lt 20 ]; do
    for f in "$RT"/mango-*.sock; do
        [ -S "$f" ] || continue
        mango_sock="$f"
        break
    done
    [ -n "$mango_sock" ] && break
    sleep 0.05
    i=$((i + 1))
done
if [ -n "$mango_sock" ]; then
    case "$mango_sock" in
        "$RT"/*) export MANGO_INSTANCE_SIGNATURE="$mango_sock" ;;
        *) unset MANGO_INSTANCE_SIGNATURE ;;
    esac
else
    unset MANGO_INSTANCE_SIGNATURE
fi

WAYLAND_DISPLAY="$(basename "$sock")"
export WAYLAND_DISPLAY
export DARTH_VIRTUAL_SESSION_RT="$RT"

# Run the wrapped command in the background and wait for it, so signals
# interrupt the wait immediately and cleanup can terminate the command.
"$@" &
CMD_PID=$!
wait "$CMD_PID"
cmd_rc=$?
CMD_PID=""
exit "$cmd_rc"

