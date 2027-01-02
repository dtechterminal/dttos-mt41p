# The test of 160 MHz on 5 GHz

**Not done yet.** It needs the owner's yes. It takes about an hour. Why, and the known
faults: [wifi-160mhz.md](https://github.com/dtechterminal/DTTOS-wrt-main/blob/main/notes/research/wifi-160mhz.md)
in the parent.

Nothing is written to the flash. `tools/wifi-160-test.sh` puts the new country rules, the new
Channel AI and the WiFi settings of the test into RAM, over the router's own. **Pulling the
plug or a restart gives back the router as it is today.** The kernel, the WiFi driver and the
offload are the ones that run now; this work does not change them.

## When WiFi is off

| | 5 GHz | 2.4 GHz, cable, Internet |
|---|---|---|
| Start with the new rules | on, perhaps a few seconds off | on |
| Each change to 80 MHz (3 times) | about 5 s | on |
| Each change to 160 MHz (3 times) | about 65 s | on |
| The made-up radar | 0 to 65 s | on |
| Back | about 5 s | on |

About 5 minutes in all, spread over the hour. 2.4 GHz should not notice anything; the test looks.

## How it comes back by itself

A watch on the router needs no connection to this PC. After 15 minutes without a command, or
90 minutes in all, it puts everything back. If 5 GHz does not send within 3 minutes of that,
it restarts the router (about 2 minutes without Internet). If 5 GHz does not start at 160 MHz
within 150 seconds, everything goes back at once. Tried on a PC: `tests/wifi-160.sh`.

## What the owner does

Before:

1. Choose an hour without calls or large downloads. Nobody changes the router's pages meanwhile.
2. Take the WiFi 6 phone that can do 160 MHz. Put it 2 to 3 m from the router, in sight, on its charger.
3. Set its screen to stay on as long as it can, and switch mobile data off.
4. Join the 5 GHz WiFi of this router. Close other apps.

In the test:

5. Open the address that the person who runs the test gives. The page says "Ready". Leave it open. Nothing is installed.
6. The transfers start by themselves: six times a minute down and a minute up, then five minutes down.
7. Between them WiFi goes away for up to about a minute. The page says "No connection" and goes on by itself.
8. If it stays so for more than 2 minutes: is the phone on another WiFi, or on 2.4 GHz? Join 5 GHz again.
9. In the 160 MHz rounds look at the WiFi details of the phone: "link speed" above 1201 Mbit/s means 160 MHz. At
   80 MHz it is 1201 at most. Less than that does not say 80 MHz: the router's own list says which it is.

After: mobile data on again, and look whether the devices at home are back on WiFi.

The other end is a PC on the cable with `tools/wifi-160-page.py`. Its test: `tests/wifi-160-page.sh`.

## What runs

| Minutes | What |
|---|---|
| 0 to 5 | Read only: version, channel, heat, WED, errors in the kernel log. The files go to `/tmp/w160`. Stop here when anything is not as usual |
| 5 to 8 | `wifi-160-test.sh start`. `iw reg get` has to say DFS-ETSI. 5 GHz has to send as before |
| 8 to 38 | Six rounds: **80, 160, 160, 80, 80, 160** MHz, so that the time of day and the heat hit both alike. `width`, 1 minute of rest, 1 minute down, 1 minute up, each with `look 30`. In the 160 rounds also: does the device take 160 MHz (its rate says so)? |
| 38 to 44 | The longest load: 160 MHz, 5 minutes of download, `look` each minute: heat |
| 44 to 50 | `radar`. 5 GHz has to leave 52 to 64, the log has to say so, the device has to come back, 2.4 GHz devices have to stay |
| 50 to 55 | The kernel log: new messages of mt7915e or WED. `stop` |
| 55 to 60 | Look that everything is as before: channel, width, rules, devices |

The PC reaches the router over the cable, so the test never loses its own way to it. When another router
is between the two, look first how fast that path is: it must not be the limit. No other test may
use 5 GHz nearby at the same time, least of all on channels 36 to 64.

## Stop at once

- the chip reaches 105 C (it protects itself from 110 C);
- a hang of the chip or the WED, or a reset in the kernel log;
- a device on 2.4 GHz or on the cable loses its connection.

## What counts as passed

- 5 GHz starts at 160 MHz all three times, and the device uses 160 MHz;
- no error of the chip or the WED, and never more than 105 C;
- after the radar it sends on a channel that is allowed;
- `stop` gives back what was there.

The speed does not decide whether it is offered, but what the page says: with stock firmware 160 MHz
brought little (520 against 321 to 463 Mbit/s down, and more repeated frames).

Passed: a file `device/files/lib/cortex/wifi-tested` with the line `14c3:7906 160`, and the
results in `board-facts.md`. 80 MHz stays the default. Not passed: no such file, and the page
goes on saying that the radio has not passed its test.

## The commands

On the PC, in a new folder: `tools/wifi-160-test.sh`; `regulatory.db` out of the release that the parent
pins (`configs/regdb.pin`); from luci-cortex `packages/cortex-chanai/files/cortex-chanai.uc`, and
`files/lib/cortex/` as `ucode/cortex/`, and beside them `common.uc` and `news.uc` of `cortex-common` and
`speedtest.uc` of `cortex-speedtest`: an older firmware has older ones, or none. Then the folder goes to
`/tmp/w160`. `start` looks first whether all of it loads, and changes nothing when it does not. Then

```
sh /tmp/w160/wifi-160-test.sh start
sh /tmp/w160/wifi-160-test.sh width 160
sh /tmp/w160/wifi-160-test.sh look 30
sh /tmp/w160/wifi-160-test.sh radar
sh /tmp/w160/wifi-160-test.sh stop
```

## What this test does not show

A real radar, false radar over days, several devices at once, and the pages on the router (they
were looked at in a browser on a PC). After the first update with it: a day at 160 MHz, then look
at the log for radar.
