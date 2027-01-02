#!/usr/bin/env bash
# tools/wifi-160-page.py on this PC, with curl in the place of the phone: does a
# transfer start only when the page is open, is each way counted, does it go on after
# the phone was away? In a network of its own.
. "$(dirname "$0")/apart.sh"
set -u
[ -n "${IN_NET:-}" ] || exec unshare -Urn env IN_NET=1 bash "$0"
ip link set lo up
P=$(cd "$(dirname "$0")/.." && pwd)/tools/wifi-160-page.py
T=$(mktemp -d); export W160_PAGE=$T/p
bad=0
ok() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: '$3', wanted '$2'"; bad=1; fi; }
U=http://127.0.0.1:8160
python3 "$P" serve 127.0.0.1 >/dev/null & s=$!
trap 'kill $s 2>/dev/null; rm -rf "$T"' EXIT
sleep 1
ok "no page open: no transfer" "the page is not open on the phone" "$(python3 "$P" go a 1 1 2>&1)"
ok "the page is there" 1 "$(curl -s $U/ | grep -c 'Leave this page open')"
ok "nothing else" "404 404" "$(curl -s -o /dev/null -w '%{http_code} ' $U/etc/passwd; curl -s -o /dev/null -w '%{http_code}' "$U/down?../x")"
phone() {	# as the page does
	curl -s $U/job >/dev/null
	(python3 "$P" go "$1" 5 5 >"$T/out") & g=$!
	sleep 1; id=$(curl -s $U/job | sed 's/.*"id": \([0-9]*\).*/\1/')
	e=$((SECONDS + 5)); while [ $SECONDS -lt $e ]; do curl -s "$U/down?$id" >/dev/null; done
	head -c 4000000 /dev/zero >"$T/z"
	e=$((SECONDS + 5)); while [ $SECONDS -lt $e ]; do curl -s --data-binary @"$T/z" "$U/up?$id"; done
	wait $g; cat "$T/out"
}
n='[1-9][0-9]*'
r=$(phone one); ok "both ways counted ($r)" 1 "$(echo "$r" | grep -cx "one: down $n Mbit/s, up $n Mbit/s")"
timeout 1 curl -s --limit-rate 1000 "$U/down?1" >/dev/null
r=$(phone two); ok "again, after one that was cut off ($r)" 1 "$(echo "$r" | grep -cx "two: down $n Mbit/s, up $n Mbit/s")"
[ $bad = 0 ] && echo "The page measures both ways."
exit $bad
