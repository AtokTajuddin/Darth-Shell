#!/bin/sh
# tests/clean_exit.sh — verify Darth Shell maps layer "darth" and exits 0 on SIGTERM.
# Target: Task 5 (M0 plan: signalfd SIGTERM -> exit 0; layer namespace "darth").
#
# Usage: tests/clean_exit.sh [path/to/darth]   (default: ./zig-out/bin/darth)
#
# Runs inside an isolated headless mango session via tests/virtual_session.sh
# (never touches the primary mango session). Requires: mango; mmsg is checked
# when present and skipped (non-fatal) when absent.
set -u

script_dir="$(cd -- "$(dirname -- "$0")" && pwd)"
self="$script_dir/$(basename -- "$0")"
if [ -z "${DARTH_VIRTUAL_SESSION_RT:-}" ] || [ "${DARTH_VIRTUAL_SESSION_RT:-}" != "${XDG_RUNTIME_DIR:-}" ]; then
    if [ ! -x "$script_dir/virtual_session.sh" ]; then
        echo "clean_exit: FAIL: tests/virtual_session.sh not found/executable" >&2
        exit 2
    fi
    exec "$script_dir/virtual_session.sh" "$self" "$@"
fi

bin="${1:-./zig-out/bin/darth}"
if [ ! -x "$bin" ]; then
    echo "clean_exit: FAIL: binary not found or not executable: $bin" >&2
    exit 2
fi

log="$(mktemp "${TMPDIR:-/tmp}/darth-clean.XXXXXX")" || { echo "clean_exit: FAIL: mktemp failed" >&2; exit 2; }
pid=""

is_running() {
    case "${1:-}" in
        ''|*[!0-9]*) return 1 ;;
    esac
    _p="$1"
    if [ -r "/proc/$_p/stat" ]; then
        _state="$(awk '{print $3}' "/proc/$_p/stat" 2>/dev/null)"
        case "$_state" in
            ""|Z|X) return 1 ;;
            *) return 0 ;;
        esac
    fi
    if kill -0 "$_p" 2>/dev/null; then
        return 0
    fi
    return 1
}

cleanup() {
    if [ -n "$pid" ] && is_running "$pid"; then
        kill -TERM "$pid" 2>/dev/null || true
        _i=0
        while [ "$_i" -lt 10 ] && is_running "$pid"; do
            sleep 0.1
            _i=$((_i + 1))
        done
        kill -KILL "$pid" 2>/dev/null || true
    fi
    if [ -n "$pid" ]; then
        wait "$pid" 2>/dev/null || true
    fi
    pid=""
    rm -f "$log"
}
trap cleanup 0
trap 'exit 129' 1
trap 'exit 130' 2
trap 'exit 143' 15

"$bin" >"$log" 2>&1 &
pid=$!

sleep 1

if ! is_running "$pid"; then
    wait "$pid"
    rc=$?
    pid=""
    echo "clean_exit: FAIL: darth exited before SIGTERM check (exit=$rc)" >&2
    if [ -s "$log" ]; then
        sed 's/^/  /' "$log" >&2
    fi
    exit 1
fi

layer_check="skipped"
if command -v mmsg >/dev/null 2>&1; then
    layers="$(mmsg get all-layers 2>&1)"
    mrc=$?
    if [ "$mrc" -ne 0 ]; then
        echo "clean_exit: WARN: mmsg get all-layers failed (rc=$mrc); layer check skipped: $layers" >&2
    elif printf '%s\n' "$layers" | grep -q 'darth'; then
        echo "clean_exit: PASS: layer 'darth' present in mmsg get all-layers"
        layer_check="pass"
    else
        echo "clean_exit: FAIL: 'darth' not found in mmsg get all-layers" >&2
        layer_check="fail"
    fi
else
    echo "clean_exit: INFO: mmsg not found; skipping layer check"
fi

kill -TERM "$pid" 2>/dev/null || true

i=0
while [ "$i" -lt 20 ] && is_running "$pid"; do
    sleep 0.1
    i=$((i + 1))
done

if is_running "$pid"; then
    echo "clean_exit: FAIL: darth still running 2s after SIGTERM — Task 5 requires signalfd handler exiting 0" >&2
    kill -KILL "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    pid=""
    exit 1
fi

wait "$pid"
rc=$?
pid=""

echo "clean_exit: darth exit code after SIGTERM = $rc"
term_ok=0
if [ "$rc" -eq 0 ]; then
    term_ok=1
    echo "clean_exit: PASS: exited 0 on SIGTERM"
elif [ "$rc" -eq 143 ]; then
    echo "clean_exit: FAIL: exit code 143 (default SIGTERM termination, not handled) — Task 5 requires signalfd handler exiting 0" >&2
else
    echo "clean_exit: FAIL: exit code $rc (expected 0) — Task 5 requires clean SIGTERM exit" >&2
fi

if [ "$term_ok" -eq 1 ] && [ "$layer_check" != "fail" ]; then
    echo "clean_exit: PASS"
    exit 0
fi
exit 1

