#!/bin/sh
# Usage: tests/probe.sh ./zig-out/bin/darth
set -eu
bin="${1:-./zig-out/bin/darth}"
out="$("$bin" --probe)"
echo "$out"
echo "$out" | grep -q 'compositor=[1-9]'
echo "$out" | grep -q 'shm=[1-9]'
echo "$out" | grep -q 'layer_shell=[1-9]'
echo "$out" | grep -Eq 'outputs=[1-9]'
