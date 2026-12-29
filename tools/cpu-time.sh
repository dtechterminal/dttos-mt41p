#!/bin/sh
# What each processor of the router does, for the trials in notes/wifi-offload.md.
# Runs on the router, writes nothing, and only reads /proc/stat and /proc/uptime:
#
#   backups/router/r "$(cat tools/cpu-time.sh)"            looks for 5 seconds
#   backups/router/r "N=30; $(cat tools/cpu-time.sh)"      for 30
#
# One line for each processor, in per cent of the time that has passed:
#
#   cpu0  irq  26  softirq  33  idle  41  other   0  missing   0
#
# "irq" and "softirq" together are what interrupts take. An interrupt that nobody
# serves comes again at once. In an emulator (2026-12-28) the two were then 57 to 100
# together on a quiet processor. Do not look at "idle": it still said 40 to 100. With
# nothing running, more than about 20 in these two is the sign.
# /proc/interrupts does not show it when it is the line of a PCIe port. A fast
# download has much "softirq" too, so look at a quiet router first. "missing" is time
# that the kernel has not counted at all: near 100 is a processor that stands still.
PROC=${CPU_PROC:-/proc}
look() { cut -d' ' -f1 "$PROC/uptime"; grep '^cpu[0-9]' "$PROC/stat"; }
before=$(look)
sleep "${N:-5}"
printf '%s\n' "$before" "$(look)" | awk '
NF == 1 { t[++n] = $1; next }
{
	if (n == 1)
		name[++cpus] = $1
	irq[n, $1] = $7
	soft[n, $1] = $8
	idle[n, $1] = $5 + $6
	other[n, $1] = $2 + $3 + $4 + $9
}
END {
	# the kernel counts in hundredths of a second
	all = (t[2] - t[1])
	if (n != 2 || all <= 0) {
		print "cannot read the times"
		exit 1
	}
	for (i = 1; i <= cpus; i++) {
		c = name[i]
		a = (irq[2, c] - irq[1, c]) / all
		b = (soft[2, c] - soft[1, c]) / all
		d = (idle[2, c] - idle[1, c]) / all
		e = (other[2, c] - other[1, c]) / all
		m = 100 - a - b - d - e
		printf "%s  irq %3.0f  softirq %3.0f  idle %3.0f  other %3.0f  missing %3.0f\n", c, a, b, d, e, m < 0 ? 0 : m
	}
}'
