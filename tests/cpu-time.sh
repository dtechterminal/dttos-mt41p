#!/usr/bin/env bash
# tools/cpu-time.sh on the PC, with made-up times: does it see an interrupt without
# end, and a processor that stands still?
#   tests/cpu-time.sh [<shell>...]    default: sh
set -u
cd "$(dirname "$0")/.."
SHELL_CMD=("${@:-sh}")
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
BAD=0
is() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "BAD   $1: '$3', wanted '$2'"; BAD=1; fi; }

# now <uptime> <cpu0: user nice system idle iowait irq softirq steal> <cpu1: ...>
now() {
	echo "$1 1.00" >"$T/proc/uptime"
	printf 'cpu  1 2 3 4 5 6 7 8 0 0\ncpu0 %s 0 0\ncpu1 %s 0 0\nintr 1 2 3\nctxt 5\n' "$2" "$3" >"$T/proc/stat"
}
mkdir -p "$T/proc"
# the time that passes
cat >"$T/run" <<'EOF'
sleep() { echo "$1" >"$CPU_PROC/slept"; mv "$CPU_PROC/uptime2" "$CPU_PROC/uptime"; mv "$CPU_PROC/stat2" "$CPU_PROC/stat"; }
. tools/cpu-time.sh
EOF
# case <what> <expected> <seconds> <cpu0 after> <cpu1 after>, both began at 100 of each
try() {
	now "$((1000 + $3)).50" "$4" "$5"
	mv "$T/proc/uptime" "$T/proc/uptime2"; mv "$T/proc/stat" "$T/proc/stat2"
	now 1000.50 "100 100 100 100 100 100 100 100" "100 100 100 100 100 100 100 100"
	is "$1" "$2" "$(N=$3 CPU_PROC=$T/proc "${SHELL_CMD[@]}" "$T/run" 2>&1)"
	is "$1: it waited" "$3" "$(cat "$T/proc/slept")"
}
try "a quiet router" \
"cpu0  irq   1  softirq   2  idle  95  other   2  missing   0
cpu1  irq   0  softirq   0  idle 100  other   0  missing   0" 10 \
	"105 100 115 1000 150 110 120 100" "100 100 100 1100 100 100 100 100"
try "an interrupt without end on the first processor" \
"cpu0  irq  46  softirq  53  idle   0  other   1  missing   0
cpu1  irq   0  softirq   1  idle  80  other  19  missing   0" 5 \
	"100 100 105 100 100 330 365 100" "160 100 135 500 100 100 105 100"
try "a processor that stands still" \
"cpu0  irq   0  softirq   0  idle 100  other   0  missing   0
cpu1  irq   0  softirq   0  idle   0  other   0  missing 100" 5 \
	"100 100 100 600 100 100 100 100" "100 100 100 100 100 100 100 100"
is "it writes nothing" "" "$(grep -nE '>|tee|echo ' tools/cpu-time.sh | grep -v '^[0-9]*:#' | grep -v 'm < 0' | grep -vE 'n == 1|all <= 0')"

exit $BAD
