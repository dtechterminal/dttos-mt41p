#!/usr/bin/env bash
# The switch driver's code for multicast groups and for trapped frames, on the
# PC: the functions are cut out of a kernel tree and run on made-up registers.
#   tests/switch.sh <kernel source tree with our patches>
set -u
SRC=${1:?usage: tests/switch.sh <kernel source tree>}/drivers/net/dsa/mt7530.c
cd "$(dirname "$0")"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

# a function: from the line before its name to the closing brace
cut_out() { awk -v f="$1" '!on && index($0, f "(") == 1 { print last; on = 1 } on { print } on && /^}/ { exit } { last = $0 }' "$SRC"; }
for f in mt7530_mdb_host_joined mt7530_port_mdb_add mt7530_port_mdb_del mt753x_conduit_state_change; do
	cut_out $f
done >"$T/driver.c"
grep -q '^mt7530_port_mdb_del' "$T/driver.c" || { echo "no switch driver in $SRC" >&2; exit 1; }
cc -Wall -Wno-unused-variable -Wno-unused-function -I"$T" -o "$T/switch" switch.c && "$T/switch"
