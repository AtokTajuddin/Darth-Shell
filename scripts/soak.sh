#!/bin/sh
# scripts/soak.sh — sample VmRSS and CPU ticks for a running darth PID.
# Used for PRD 24h memory stability target: drift <= +-5% and <= 3 MB.
#
# Usage: scripts/soak.sh <pid> [duration_seconds=86400] [interval_seconds=60] [log_csv=/tmp/darth-soak.csv]
#
# Output CSV (appended; header written only when the file is new/empty):
#   timestamp_epoch,rss_kb,cpu_ticks
# cpu_ticks = utime + stime from /proc/<pid>/stat (field 14 + 15, clock ticks).
# Stops cleanly (exit 0) when duration elapses or the process disappears; when
# the process disappears a final row "<epoch>,," is appended as an end marker.
set -u

usage() {
    echo "usage: $0 <pid> [duration_seconds=86400] [interval_seconds=60] [log_csv=/tmp/darth-soak.csv]" >&2
    exit 2
}

[ "$#" -ge 1 ] && [ "$#" -le 4 ] || usage
pid="$1"
duration="${2:-86400}"
interval="${3:-60}"
log="${4:-/tmp/darth-soak.csv}"

is_uint() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
        *) return 0 ;;
    esac
}

is_uint "$pid" && [ "$pid" -gt 0 ] || { echo "soak: FAIL: pid must be a positive integer: $pid" >&2; exit 2; }
is_uint "$duration" && [ "$duration" -gt 0 ] || { echo "soak: FAIL: duration_seconds must be a positive integer: $duration" >&2; exit 2; }
is_uint "$interval" && [ "$interval" -gt 0 ] || { echo "soak: FAIL: interval_seconds must be a positive integer: $interval" >&2; exit 2; }
[ -n "$log" ] || { echo "soak: FAIL: log_csv path is empty" >&2; exit 2; }

if [ ! -d "/proc/$pid" ]; then
    echo "soak: FAIL: process $pid not found in /proc" >&2
    exit 1
fi

if [ ! -s "$log" ]; then
    printf 'timestamp_epoch,rss_kb,cpu_ticks\n' >> "$log" 2>/dev/null || {
        echo "soak: FAIL: cannot write log file: $log" >&2
        exit 1
    }
else
    ( : >> "$log" ) 2>/dev/null || { echo "soak: FAIL: cannot append to log file: $log" >&2; exit 1; }
fi

trap 'echo "soak: interrupted; partial log kept at $log" >&2; exit 130' 1 2
trap 'echo "soak: terminated; partial log kept at $log" >&2; exit 143' 15

rss_of() {
    awk '/^VmRSS:/ { print $2; found = 1; exit } END { if (!found) print "" }' "/proc/$1/status" 2>/dev/null
}

cpu_of() {
    awk '{ sub(/^.*\) /, ""); print $12 + $13; exit }' "/proc/$1/stat" 2>/dev/null
}

start="$(date +%s)"
end=$((start + duration))
samples=0

while :; do
    now="$(date +%s)"
    rss="$(rss_of "$pid")"
    cpu="$(cpu_of "$pid")"

    if [ -z "$rss" ] || [ -z "$cpu" ]; then
        printf '%s,,\n' "$now" >> "$log"
        echo "soak: process $pid disappeared; final marker row appended; samples=$samples log=$log"
        exit 0
    fi

    printf '%s,%s,%s\n' "$now" "$rss" "$cpu" >> "$log" || {
        echo "soak: FAIL: write failed: $log" >&2
        exit 1
    }
    samples=$((samples + 1))

    if [ "$now" -ge "$end" ]; then
        echo "soak: duration ${duration}s reached; samples=$samples log=$log"
        exit 0
    fi

    remaining=$((end - now))
    if [ "$remaining" -le "$interval" ]; then
        sleep "$remaining"
    else
        sleep "$interval"
    fi
done

