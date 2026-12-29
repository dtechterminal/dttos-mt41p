#!/usr/bin/env bash
# The lamp service on the PC, with made-up LEDs and routes.
#   tests/lamp.sh [<shell>...]     default: sh. Another one, for example
#                                  "qemu-arm-static -L root root/bin/busybox ash"
set -u
cd "$(dirname "$0")/.."
SHELL_CMD=("${@:-sh}")
T=$(mktemp -d)
trap 'kill "$P" 2>/dev/null; rm -rf "$T"' EXIT
P=
BAD=0
is() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "BAD   $1: '$3', wanted '$2'"; BAD=1; fi; }

mkdir "$T/bin"
printf '#!/bin/sh\n[ "$1" != -4 ] || cat "%s/route"\n' "$T" >"$T/bin/ip"
printf '#!/bin/sh\ncat "%s/uci"\n' "$T" >"$T/bin/uci"
chmod +x "$T/bin/ip" "$T/bin/uci"
: >"$T/route"
: >"$T/uci"
for c in red green blue; do
	mkdir -p "$T/leds/$c:status"
	echo timer >"$T/leds/$c:status/trigger"
	echo 9 >"$T/leds/$c:status/brightness"
done
export PATH=$T/bin:$PATH LAMP_LEDS=$T/leds LAMP_STEP=0.1

shows() { cat "$T"/leds/{red,green,blue}:status/brightness | tr -d '\n'; }
run() { "${SHELL_CMD[@]}" device/files/usr/libexec/mt41p-lamp "$@"; }
# with exec: so that $! is the service itself, and kill ends it
start() { exec "${SHELL_CMD[@]}" device/files/usr/libexec/mt41p-lamp; }

start & P=$!
sleep 1
is "no Internet: red" 100 "$(shows)"
is "it stops a blinking of its own" none "$(cat "$T/leds/red:status/trigger")"
echo "default via 192.0.2.1 dev wan" >"$T/route"
sleep 1
is "Internet: white" 111 "$(shows)"
: >"$T/route"
sleep 1
is "Internet gone: red again" 100 "$(shows)"
kill "$P"
run off
is "off" 000 "$(shows)"

echo "system.x.sysfs='green:status'" >"$T/uci"
echo 7 >"$T/leds/green:status/brightness"
start & P=$!
sleep 1
is "a colour somebody configured is left alone" 170 "$(shows)"

[ $BAD = 0 ] && echo "All passed."
exit $BAD
