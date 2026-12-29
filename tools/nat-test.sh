#!/usr/bin/env bash
# Measures the hardware NAT for the ways that providers use: IPv4 and IPv6, plain,
# with a VLAN tag, with PPPoE, and with both.
#
#   tools/nat-test.sh start               puts the test program on the computer in the
#                                         LAN and says how to start it there
#   tools/nat-test.sh cases [<case>...]   measures, all cases when none is named
#   tools/nat-test.sh limits [<way>...]   what the length limits of the hardware count,
#                                         and if longer packets go to the CPU or are lost
#   tools/nat-test.sh stop                puts the router's settings back
#
#   cases: v4 v6 vlan-v4 vlan-v6 pppoe-v4 pppoe-v6 vlan-pppoe-v4 vlan-pppoe-v6
#   ways:  plain vlan pppoe vlan-pppoe
#
# The provider and a computer in the LAN are both played by one program on the
# computer at the router's LAN (tools/nat-test/ends.c): it writes and reads Ethernet
# frames itself, and changes no address, route or setting of that computer. "start"
# copies it to /tmp/nat-test there and compiles it. It needs root there once, to open
# the network sockets.
#
# One cable, from the computer to the router, is enough for the cases with a VLAN tag
# and for pppoe. The provider then comes in through the same socket as the LAN. The
# others need a second cable, from another network socket of the computer to the
# router's lan4, see WAN and WAN_IF. The computer notices that cable by itself: until
# "cases" makes lan4 the WAN it is one more LAN socket, so the computer probably gets a
# second address in the LAN by DHCP, and may then look for the router through the wrong
# cable. So give that socket of the computer no address before the cable goes in. This is
# reasoned, not tried.
#
# On the router only RAM is written, see tools/nat-test/router.sh. Its real WAN does
# not work meanwhile, and what is saved in its web interface is lost. Needs an image
# with patches 0032 to 0034 and hardware NAT on. Ask the owner first: it is a write to
# the router, if only to its RAM.
#
#   ROUTER    a command that runs its argument on the router (default backups/router/r)
#   COMPUTER  the same for the computer in the LAN (default: ssh to WATCH_FROM)
#   WATCH_FROM  user@host of that computer (default: the one that ROUTER goes through).
#             MAC, its old name, works too
#   LAN_IF    its network socket to the LAN (default: the way to the router)
#   WAN_IF    its network socket with the second cable (default: none, one cable)
#   WAN       the router's socket with the second cable (default lan4)
#   PC4       a free address in the LAN outside of what DHCP gives (default: ends in 250)
#   VLAN      the provider's tag (default 100), or "outer,inner"
#   RATE      Mbit/s of IP packets each way (default 930)
#   SECS      seconds of each measurement (default 6)
#   SIZE      bytes of each IP packet in "cases" (default: the largest that fits). Some
#             network adapters lose the largest frames with a tag: then 4 less, 1496,
#             and 1488 with PPPoE and a tag
#   SOFTWARE  yes: each case also with the hardware NAT switched off
set -euo pipefail
TOP=$(cd "$(dirname "$0")/.." && pwd)
HERE=$TOP/tools/nat-test
ROUTER=${ROUTER:-$TOP/backups/router/r}
WATCH_FROM=${WATCH_FROM:-${MAC:-$(sed -n 's/.* -J \([^ ]*\) .*/\1/p' "$ROUTER" 2>/dev/null | head -n 1)}}
WAN=${WAN:-lan4} VLAN=${VLAN:-100} RATE=${RATE:-930} SECS=${SECS:-6} SOFTWARE=${SOFTWARE:-} SIZE=${SIZE:-}
DIR=/tmp/nat-test	# on the computer
CASES=(v4 v6 vlan-v4 vlan-v6 pppoe-v4 pppoe-v6 vlan-pppoe-v4 vlan-pppoe-v6)
WAYS=(plain vlan pppoe vlan-pppoe)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

die() { printf 'STOP: %s\n' "$*" >&2; exit 1; }
usage() { sed -n '2,/^set /p' "$0" | sed 's/^# \{0,1\}//;$d' >&2; exit 2; }
on() { "$ROUTER" "$1" </dev/null; }
pc() {
	if [ -n "${COMPUTER:-}" ]; then "$COMPUTER" "$1"; else ssh -q -o BatchMode=yes "$WATCH_FROM" "$1"; fi
}
ends() { pc "$DIR/ends do $DIR/ctl $*" </dev/null; }
r() { on "sh /tmp/nat-test.sh $*"; }

# the router's part, and what there is
router_ready() {
	on "cat > /tmp/nat-test.sh <<'NAT-TEST-END'
$(cat "$HERE/router.sh")
NAT-TEST-END" || die "the router does not answer"
	facts=$(r facts)
	is() { grep -qx -- "$1" <<<"$facts"; }
	is 'driver=yes' || die "this is not our firmware"
	[ -z "$(sed -n 's/^unsaved=//p' <<<"$facts")" ] ||
		die "there are changes in the web interface that are not saved. Save them or throw them away first"
	! is 'trial=yes' || die "this start is on trial, the router goes back to stock in some minutes. First, on the router: boot-guard keep. After that it does not go back by itself any more, so ask the owner"
	lan4=$(sed -n 's/^lan4=//p' <<<"$facts")
	[ -n "$lan4" ] || die "the router's LAN has no address"
	pc4=${PC4:-${lan4%.*}.250}
}

ends_ready() {
	socks=$(ends hello) || die "the program on the computer does not run. See: $0 start"
	read -r _ lan_if _ wan_if <<<"$socks"
	one=; [ "$lan_if" != "$wan_if" ] || one=yes
	[ -n "$one" ] || is "cable=$WAN" || die "no cable in the router's $WAN. WAN names another socket"
}

# The way to the provider: way <plain|vlan|pppoe|vlan-pppoe>. Sets the words for the
# program and for the table, says no when it needs the second cable.
way() {
	local dev=$WAN proto=static said
	words="lan4=$lan4 pc4=$pc4" tags="0 0" sid=0
	case $1 in *pppoe) proto=pppoe words+=" pppoe=1" ;; esac
	case $1 in
	vlan*)
		words+=" vlan=$VLAN" tags="${VLAN/,/ }"
		[ "$tags" != "$VLAN" ] || tags+=" 0"
		[ -z "$one" ] || dev=$near
		dev+=.${VLAN/,/.}
		;;
	plain) [ -z "$one" ] || return 1 ;;
	*) [ -z "$one" ] || dev=$(sed -n 's/^lan=//p' <<<"$facts") ;;
	esac
	said=$(r wan "$dev" $proto) || die "the router: $said"
	printf '\n== %s, WAN on %s. %s\n' "$1" "$dev" "$said"
	if [ $proto = pppoe ]; then
		sid=$(ends pppoe) || die "the provider: $sid"
		sid=${sid#session }
	fi
}

# The router's socket at which the computer is (for the tag on the same cable)
near_socket() {
	near=${NEAR:-$(sed -n 's/^cable=//p' <<<"$facts" | grep -vx "$WAN" | head -n 1)}
	[ -n "$near" ] || die "in which socket of the router is the computer? NEAR=lan1 names it"
	[ -z "$one" ] || [ "$(grep -c '^cable=' <<<"$facts")" = 1 ] || [ -n "${NEAR:-}" ] ||
		die "more than one cable is in the router. NEAR=lan1 names the one of the computer"
}

# measure <4|6> <warm> <secs> <words>: a run, and what the router does meanwhile
measure() {
	local fam=$1 warm=$2 secs=$3; shift 3
	ends run "$words ip=$fam warm=$warm secs=$secs ${SIZE:+size=$SIZE }$*" > "$T/run" 2>&1 &
	local run=$!
	# half a second for its start, and the look has to end before the run does
	sleep "$(awk "BEGIN { print $warm + 0.7 }")"
	r look $((secs > 2 ? secs - 2 : 1)) "$fam" "${tags% *}" "${tags#* }" "$sid" "$pc4" > "$T/look" || true
	wait $run || die "$(cat "$T/run")"
	cat "$T/run" "$T/look" >> "$T/log"
}
val() { sed -n "s/^$1 //p" "$2"; }
part() { sed -n "s/.*\b$1=\([^ ]*\).*/\1/p" <<<"$2"; }

# loss <line of the program>: percent of its packets that did not arrive
loss() { awk "BEGIN { printf \"%.2f\", 100 * $(part lost "$1") / ($(part sent "$1") + 1e-9) }"; }

# line <what>: one line of the table for each direction of the last run
line() {
	local d l up down wrong hw
	up=$(val 'table up' "$T/look") down=$(val 'table down' "$T/look")
	wrong=$(($(part wrong "$up") + $(part wrong "$down") + 0))
	hw="up $(part right "$up") down $(part right "$down")"
	[ -n "$up" ] || hw="no table"
	[ $wrong = 0 ] || hw+=", WRONG $wrong"
	for d in up down; do
		l=$(val $d "$T/run")
		[ -n "$l" ] || continue
		printf '%-14s %-10s %5s %8s %7s %9s  %-22s %s\n' "$1" "$2 $d" "$(part mbit "$l")" \
			"$(loss "$l")%" \
			"$(cut -d' ' -f1 <<<"$(val cpu "$T/look")")%" "$(val packets "$T/look")" "$hw" \
			"$(sed -n 's/^bad //p' "$T/run" | tr '\n' ' ')"
	done
	sed -n 's/^odd /  /p; s/^\(size\|toobig\|warning\) /  &/p
		s/^mss /  largest TCP segment told to the other end: /p
		s/^ttl-kept \(.*\)/  TTL as before in \1 packets: the kernel does that (GRO), the hardware should not/p' "$T/run" |
		awk -v want="$3" '$1 == "size" && $2 == want { next } { print }'
	sed -n 's/^wrong /  WRONG ENTRY: /p' "$T/look" | head -n 2
	sed -n 's/^frame /  first wrong frame: /p' "$T/run"
}

one_case() {
	local w=${1%-v?} fam=${1##*v} max=1500 mode
	case $1 in v4 | v6) w=plain ;; *pppoe*) max=1492 ;; esac
	[ "$w" = "$now" ] || {
		way "$w" || { printf '\n== %s: needs the second cable, left out\n' "$1"; return 0; }
		now=$w
		printf '%-14s %-10s %5s %8s %7s %9s  %-22s %s\n' case what Mbit/s lost CPU "to CPU/s" \
			"in hardware" "wrong frames"
	}
	for mode in "" ${SOFTWARE:+N}; do
		[ -z "$mode" ] || r set ppe N
		measure "$fam" 3 "$SECS" l4=tcp dir=down rate="$RATE"
		line "$1${mode:+ (soft)}" TCP $max
		measure "$fam" 3 "$SECS" l4=tcp dir=up rate="$RATE"
		line "$1${mode:+ (soft)}" TCP $max
		# with another DSCP, and now and then a packet that is not like the others
		measure "$fam" 3 "$SECS" l4=udp dir=down tos=0x28 odd=zero,frag,opt,ttl rate="$RATE"
		line "$1${mode:+ (soft)}" UDP $max
		measure "$fam" 3 "$SECS" l4=udp dir=up tos=0x28 odd=zero,frag,opt,ttl,long rate="$RATE"
		line "$1${mode:+ (soft)}" UDP $max
		[ -z "$mode" ] || r set ppe Y
	done
}

# Where do UDP packets of so many bytes go? went <4> <dir> <bytes> sets
#   went   "in hardware", "to the CPU", "dropped" (lost, and the CPU has not seen them)
#          or "unclear"
#   seen   the numbers behind it
went() {
	local l lost cpu
	measure "$1" 1 3 l4=udp dir="$2" size="$3" rate=100
	l=$(val "$2" "$T/run") cpu=$(val packets "$T/look")
	[ -n "$cpu" ] && [ "0$(part sent "$l")" -gt 0 ] || die "no measurement: $(cat "$T/run" "$T/look")"
	lost=$(loss "$l")
	seen="$lost% lost, $cpu packets/s at the CPU"
	# 100 Mbit/s are 8000 packets of this length and more in a second
	if [ "$cpu" -ge 3000 ]; then
		went="to the CPU"
	elif [ "${lost%.*}" -ge 50 ]; then
		went=dropped
	elif [ "${lost%.*}" -ge 5 ]; then
		went=unclear
	else
		went="in hardware"
	fi
}

one_limit() {
	local n low high mid dir found how over
	way "$1" || { printf '\n== %s: needs the second cable, left out\n' "$1"; return 0; }
	is 'mtu=yes' || die "this image has no /sys/kernel/debug/ppe/mtu (patch 0034)"
	# "drop" is a register in front of the limits that is only looked at (0x1fb50f00).
	# By its name in stock's hw_nat.ko, PPE_MTU_DRP, longer frames than that are dropped
	echo "limits before the test: $(r mtus | paste -sd, -)"
	# as in the test of the driver: all of UDP, to see the hardware alone
	r set ppe_pppoe_udp Y
	for dir in up down; do
		r mtu all
		went 4 $dir 1400
		[ "$went" = "in hardware" ] ||
			{ echo "$1 $dir: 1400 bytes do not go through the hardware at all: $went ($seen)"; continue; }
		found= how=
		for n in 0 1 2 3 4 5 6; do
			r mtu $n 1000
			went 4 $dir 1400
			r mtu all
			[ "$went" != "in hardware" ] || continue
			how+=" $n: $went ($seen);"
			[ "$went" = unclear ] || found+=" $n"
		done
		how=${how%;}
		echo "$1 $dir: limits that count:${how:- none}"
		for n in $found; do
			r mtu "$n" 1400
			low=1340 high=1420 over=	# goes, does not go
			while [ $((high - low)) -gt 1 ]; do
				mid=$(((low + high) / 2))
				went 4 $dir $mid
				case $went in
				"in hardware") low=$mid ;;
				unclear) break ;;
				*) high=$mid over=$went ;;
				esac
			done
			r mtu all
			[ "$went" != unclear ] ||
				{ echo "$1 $dir: with limit $n at 1400, unclear at $mid bytes ($seen)"; continue; }
			echo "$1 $dir: with limit $n at 1400, IP packets of up to $low bytes go through the hardware (it counts $((1400 - low)) more). Longer ones: ${over:-not seen}"
		done
	done
	r set ppe_pppoe_udp N
}

case ${1:-} in
start)
	router_ready
	is 'table=yes' || echo "This image has no table of the hardware NAT to look at."
	[ "$(pc 'uname -s')" = Darwin ] && way_to='route -n get' field='/interface:/ { print $2 }' ||
		way_to='ip -o route get' field='{ for (i = 1; i < NF; i++) if ($i == "dev") print $(i + 1) }'
	LAN_IF=${LAN_IF:-$(pc "$way_to $lan4" | awk "$field")}
	[ -n "$LAN_IF" ] || die "which network socket of the computer goes to the router? LAN_IF names it"
	[ -z "${WAN_IF:-}" ] ||
		echo "The computer's $WAN_IF must have no address in the LAN before its cable is in $WAN, see the top of $0"
	pc "mkdir -p $DIR && cat > $DIR/ends.c && cc -O2 -Wall -o $DIR/ends $DIR/ends.c" < "$HERE/ends.c" ||
		die "the computer cannot build the program. On a Mac: xcode-select --install"
	cat <<-E
	Now somebody at the computer in the LAN opens a terminal and leaves this running:

	    sudo $DIR/ends serve $DIR/ctl $LAN_IF ${WAN_IF:-}

	It says "ready". Then: $0 cases
	E
	;;
cases | limits)
	what=$1; shift
	[ $# -gt 0 ] || { [ "$what" = cases ] && set -- "${CASES[@]}" || set -- "${WAYS[@]}"; }
	for c; do
		if [ "$what" = cases ]; then all=" ${CASES[*]} "; else all=" ${WAYS[*]} "; fi
		[[ $all == *" $c "* ]] || usage
	done
	router_ready
	ends_ready
	near_socket
	[ "$(sed -n 's/^switch=//p' <<<"$facts")" = Y ] ||
		echo "The hardware NAT is switched off or not there: this measures the software."
	trap 'r back || echo "The settings come back by themselves in 8 minutes, or with a restart."; rm -rf "$T"' EXIT
	trap 'exit 1' INT TERM
	now=
	for c; do
		if [ "$what" = cases ]; then one_case "$c"; else one_limit "$c"; fi
	done
	echo
	;;
stop)
	router_ready
	r back
	ends quit >/dev/null 2>&1 || true
	;;
*) usage ;;
esac
