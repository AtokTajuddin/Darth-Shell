#!/bin/sh
# tests/idle_check.sh — verify Darth Shell does not busy-loop while idle.
# Target: Task 5 (M0 plan: epoll_create1/epoll_ctl/epoll_wait level-triggered event
# loop + signalfd, idle zero-wake, epoll_wait/epoll_pwait <= 10 calls in 3s).
#
# Usage: tests/idle_check.sh [path/to/darth]   (default: ./zig-out/bin/darth)
#
# Runs inside an isolated headless mango session via tests/virtual_session.sh
# (never touches the primary mango session). Requires: strace, timeout, mango.
# Traced syscalls: epoll_wait, epoll_pwait, epoll_ctl (epoll_ctl counted separately).
# Pass criterion: total epoll_wait + epoll_pwait syscalls during the 3s idle window <= 10.
set -u

script_dir="$(cd -- "$(dirname -- "$0")" && pwd)"
self="$script_dir/$(basename -- "$0")"
if [ -z "${DARTH_VIRTUAL_SESSION_RT:-}" ] || [ "${DARTH_VIRTUAL_SESSION_RT:-}" != "${XDG_RUNTIME_DIR:-}" ]; then
    if [ ! -x "$script_dir/virtual_session.sh" ]; then
        echo "idle_check: FAIL: tests/virtual_session.sh not found/executable" >&2
        exit 2
    fi
    exec "$script_dir/virtual_session.sh" "$self" "$@"
fi

bin="${1:-./zig-out/bin/darth}"
MAX_WAITS=10
DURATION=3

if [ ! -x "$bin" ]; then
    echo "idle_check: FAIL: binary not found or not executable: $bin" >&2
    exit 2
fi
for tool in strace timeout; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "idle_check: FAIL: $tool not found in PATH" >&2
        exit 2
    fi
done

tmp="$(mktemp "${TMPDIR:-/tmp}/darth-idle.XXXXXX")" || { echo "idle_check: FAIL: mktemp failed" >&2; exit 2; }
errlog="$tmp.err"
cleanup_tmp() { rm -f "$tmp" "$errlog"; }
trap cleanup_tmp 0
trap 'exit 129' 1
trap 'exit 130' 2
trap 'exit 143' 15

# Inherits WAYLAND_DISPLAY / XDG_RUNTIME_DIR (pointing at the virtual session).
strace -c -f -e trace=epoll_wait,epoll_pwait,epoll_ctl -o "$tmp" timeout "$DURATION" "$bin" >/dev/null 2>"$errlog"
rc=$?

# strace -c columns: % time | seconds | usecs/call | calls | [errors] | syscall
# -> the call count is always field 4 on the summary rows.
waits="$(awk '$NF == "epoll_wait" || $NF == "epoll_pwait" { n = $4; if (n ~ /^[0-9]+$/) total += n } END { print total + 0 }' "$tmp" 2>/dev/null)"
ctls="$(awk '$NF == "epoll_ctl" { n = $4; if (n ~ /^[0-9]+$/) total += n } END { print total + 0 }' "$tmp" 2>/dev/null)"
[ -n "$waits" ] || waits=0
[ -n "$ctls" ] || ctls=0

if [ "$rc" -ne 124 ]; then
    echo "idle_check: FAIL: process did not stay alive for ${DURATION}s idle window (exit=$rc; expected timeout status 124)" >&2
    if [ -s "$errlog" ]; then
        sed 's/^/  /' "$errlog" >&2
    fi
    exit 1
fi

if [ "$waits" -le "$MAX_WAITS" ]; then
    echo "idle_check: PASS: epoll_wait+epoll_pwait=$waits (<= $MAX_WAITS), epoll_ctl=$ctls during ${DURATION}s idle window [target: Task 5]"
    if [ "$waits" -eq 0 ]; then
        echo "idle_check: WARN: no epoll_wait/epoll_pwait observed — binary is not driving an epoll loop yet (Task 5)" >&2
    fi
    exit 0
fi

echo "idle_check: FAIL: epoll_wait+epoll_pwait=$waits (> $MAX_WAITS), epoll_ctl=$ctls during ${DURATION}s idle window — busy loop; Task 5 requires epoll_wait timeout -1 / idle zero-wake" >&2
exit 1

