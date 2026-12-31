# WiFi through the hardware

**Downloads to a WiFi client run through the hardware on the router (2026-12-27): the same
speed, with 7 to 12 % CPU instead of 67 to 71 %.** The small reset of the WiFi chip works
since the second trial, with it and without.

**A full reset of the WiFi chip with this switched on froze the router, two times out of two.
After the second time it came back only when the power was cut.** The cause is known in part,
see "What is known of the cause". mt76 starts such a reset by itself when the chip's firmware
crashes. So since patch 0029 there is none any more with this switched on: **after a crash of
the chip's firmware WiFi goes off until the router is restarted, and the cables go on.** See
"When the chip does not answer". This has run on the PC only.

**On by default since 2026-12-29, the owner's decision, before the third trial.** Until that has
passed, a crash of the WiFi chip may still stop the router until the power is cut. Off:
`echo off >/etc/mt41p-wed; echo off >/etc/mt41p-wed-flows`, then a restart. The release v2026.12.1
has it off. Patches 0021 to 0030. 0029, 0030, and what
was changed in 0023, 0024 and 0028 after the second trial, have only run on the PC, see "After
the second trial".

With it on, the router ran two days as an access point without a fault of the chip (2026-12-29 to 31,
[board-facts.md](board-facts.md#two-days-in-use)). That is not the third trial: nothing crashed.

- **Confirmed**: read in the code or the stock files, seen in a test on the PC, or
  measured on the router. It says which.
- **Reported**: other people say so. Not tried here.
- **Guess**: none of these.

## How stock does it

Confirmed from the stock files, its start log and its interrupt counts:

- **To the WiFi client** (download): packet engine (PPE), then a DMA block (WDMA),
  then the WED, which puts the packets into the send rings of the MT7916. No CPU,
  no NPU, no firmware. Stock's module for it is `mt_whnat`, the WED is version 1.
- **From the WiFi client** (upload): the NPU reads the receive rings of the MT7916.
  That needs a firmware without a licence.

No stock log shows a WiFi connection in the table of the packet engine. That it
uses the first way for real traffic is likely, not confirmed.

## What we do

Only the first way. Upload stays with the CPU, the NPU is not used.

| Patch | What | Where it is |
|---|---|---|
| 0021 | the Ethernet driver no longer reserves 2304 pages of a packet buffer that has 1280 | in the kernel. **Always active, no switch.** Usable alone |
| 0022 | table entries for WiFi clients, the switch `ppe_wifi`, and `airoha_ppe_wdma_flush()`, which takes all entries of a client out | in the kernel |
| 0023 | the driver for the WED, its two device tree nodes, the pointer through which WiFi finds it | module `airoha-wed`. The pointer is in the kernel |
| 0024 | mt76 with its WED part, station numbers, removal of flows when a client leaves or moves, no flows without a key in the chip, resets of the chip, the marks of RED again after each | WiFi modules |
| 0025 | mt76: no number for two clients after a full reset of the chip. A fault of mt76 itself, also without a WED | WiFi modules. **Always active.** Usable alone |
| 0026 | a firewall reload takes the old connections out of the hardware, also those by wire | in the kernel. **Always active.** Usable alone |
| 0027 | the hardware NAT takes the lock (RCU) that its table asks for when it looks up a connection, also those by wire | in the kernel. **Always active.** Usable alone |
| 0028 | mt76: clients get data again after a full reset of the chip. A fault of mt76 itself, also without a WED | WiFi modules. **Always active.** Usable alone |
| 0029 | with the WED attached the chip is never reset in place. When it does not answer it is given up, and nobody asks it any more | kernel (the pointer), `airoha-wed`, WiFi modules. Does nothing without the WED |
| 0030 | a chip that is given up cannot leave an interrupt behind that nobody serves, and one that is lost during the start switches the WED off too | `airoha-wed`, WiFi modules. Does nothing without the WED |

What it cannot do:

- Only routed IPv4 and IPv6 connections. Traffic between WiFi and a LAN socket
  goes over the bridge and stays with the CPU, and so does a connection with a
  VLAN or PPPoE header towards the client.
- It lowers the CPU load, not the time a download takes (measured, see below).
- No counters per connection: the usage per device is too low. The counters of the WiFi
  interface do not see this traffic either (measured). Those of the client should,
  `iw dev <name> station dump`, tx bytes (read in the code, not checked).
- With traffic shaping (SQM) the hardware NAT is off, and with it this.

### Numbers of the clients

An entry names the client by a number of 8 bits, not by its address. Packets that
have left the packet engine still carry that number, and nothing shows when the
last one is gone. So a number that was in the hardware once is only given to the
same address in the same network (interface and SSID) again, until `mt7915e` is
loaded anew.

Not even the same client gets its number back at once. The number rests for a minute
after the client has left, and after a full reset of the chip. A client that is back
sooner gets another one. After the minute the number is free for this client in this
network alone, never for another one.

So one client can hold several of the 256 numbers. Counted on the PC, one client that
comes back again and again for an hour: every 30 s it holds 3 for good, every 10 s 7,
every 3 s 21, every second 61. When all are taken, new clients get a number above 255 and
stay with the CPU. Nothing else happens.

The reason for the minute is a gap when a client joins:

- **Confirmed** in the code: the chip has a record of the client from the association
  on, but its key only at the end of the handshake. After that mt76 tells it that the
  client is authorised. The descriptor in front of each packet does not ask for
  encryption, the chip decides by its record. Stock's does not ask either. The flush
  waits for the packet engine, not for the packet buffer and the rings of WDMA and WED.
- **Unknown:** whether the chip keeps the record closed until the client is authorised,
  or sends an old packet in the clear in that gap. Neither mt76 nor stock's modules
  tell, that is up to its firmware.
- **Estimate:** that after a minute nothing is left in the rings.

A new key without a new association opens no such gap: mt76 sends nothing to the chip
when a key is taken out, the old one stays until the new one is there.

### When a client may have connections in hardware

Confirmed on the PC, with the real functions of mt76 and mac80211 and a made-up
chip (`tests/wed-stations`):

- Only when it is authorised, and on an encrypted network only when the chip has
  taken its own key. "Taken" means that the firmware answered the command, mt76
  does not read a status in the answer.
- They end when it leaves, loses its authorisation, gets a new key, or goes to
  another band or SSID of this router. With a new key they come back by themselves.
- After a full reset of the chip a band gets none until all its clients and keys
  are in the chip again. If the band does not start again, there are none, and the wait
  ends with the next start.
- Until a client or a network has its new number after such a reset, nothing goes to
  the chip under the old one: no key, no beacon, no block-ack session. The old number
  may be somebody else's by then. One rare case is left, see "Unproven".
- A firewall reload ends all of them, by wire too. They come back with the next
  packets (`tests/hwnat-ppe`).

## The two trials of 2026-12-27

The first with the image 0021 to 0027, 14:10 to 14:47, the second with 0021 to 0028, 17:15
to 17:49. The same phone in the same place, about 1 m away, 5 GHz, channel 149, 80 MHz,
WPA2. A computer on lan1, "routed" means through the router's NAT and back. Mbit/s. All
measured on the router. "-" means that it was not part of that trial.

**Both switches off**

| What | First trial | Second trial |
|---|---|---|
| Start, switches, modules | as expected | as expected |
| Wired NAT, 1 connection | hardware 926 to 937 at 0 to 1 % CPU, software 900 to 916 | hardware 929 and 935 |
| Wired NAT, 8 connections | 621 to 631. No drops (one on lan1 in the whole time) | - |
| WiFi down, routed | 485 (1 connection), 474 (8), at 66 to 67 % CPU | 496 at 68 % |
| WiFi down, bridged | 492 at 68 % | - |
| WiFi up | bridged 657, routed 718 and 453, 58 to 85 % CPU | - |
| Checksum of a routed download | right, 300 MB with two firewall reloads in it | right |
| **Small reset** (`1`) | - | **passed, 6 of 6.** 900 MB with a reset in the middle are right, the phone stays |
| **Full reset** (`7`) | **failed.** The chip is back after about 4 s and the phone stays in the list, but it gets no data within 75 s. The same with OpenWrt's own mt76 | **passed, 4 of 4** (0028), three of them in the middle of 900 MB: right, the phone stays. 542 down and 629 up afterwards |

**WED attached, no WiFi connection in hardware**

| What | First trial | Second trial |
|---|---|---|
| Attach | to 0001:01:00.0, registers as expected, one `error status 00080000` | attached, 00080000 once |
| Interrupts without traffic | 42 a second, line GICv3 100 | - |
| WiFi down, routed | 540 (1), 487 (8), at 67 to 68 % CPU. The WDMA does not move | - |
| WiFi bridged | 442 down, 676 up | - |
| `wifi down`, `wifi up`, three times | fine, 511 afterwards | - |
| **Small reset** | - | **passed, 6 of 6.** Both rings keep their own memory (818d0000 and 89700000), all four lines in the log, the checksums are right |
| **Full reset**, no traffic, both switches on, no entry in the table | - | **THE ROUTER FROZE**. No answer from the first second, dead after 55 to 61 s |

**WiFi connections in hardware**

| What | First trial | Second trial |
|---|---|---|
| The entry | `ib2=00000263`, `etype=0040`: client number 1 | - |
| Checksums | right, 300 MB twice and 900 MB | right |
| Down | 4 connections, three pairs: off 503, 516, 489 at 67 to 71 % CPU, on 495, 557, 457 at 9 to 12 % | 585 at 7 % |
| Switched off in the middle of a download | the entry is gone at once, the checksum is right | - |
| 900 MB with two firewall reloads | the entry is there again after each, the checksum is right | - |
| The phone thrown off during a download | the entry is gone at once. Back after 10 s with another number | - |
| Wired NAT at the same time | 898 off, 900 on. Both share one cable, so WiFi got only 33 | - |
| `ping` to the phone under load | **42 to 51 ms** (at most 102 to 186). Off: 12 to 15 ms (at most 26 to 82) | 45 to 46, once 84, see "The waiting time" |
| 6 minutes without a break | 477 at 7 to 10 % CPU, no loss. Then the phone left by itself | - |
| Temperature of the chip | 93 to 98 °C, with the switch off 95 to 100 °C | - |
| Status bit 00040000 | 30 to 50 a minute under load. No damage seen | 751 in the whole trial, only counted |
| Status bit 00080000 | one line after the start | once for each small reset |
| **Small reset** during a download | **failed.** The entry is back after 2 s, but WiFi sends nothing any more | **passed, 3 of 3.** 900 MB are right, in 13 to 15 s. The ones without traffic were fine too |
| **Full reset** | **the router froze** (after the small reset that had failed) | not tried any more |

In the second trial the phone left the network after some small resets without traffic. It
could not be repeated: 0 of 4 in silence, 0 of 3 with a `ping`.

The protected volumes were the same as in the backup after both.

**Not tried:** IPv6, 2.4 GHz with flows, two clients, a client that moves between bands or
networks, `wifi down` during a download with flows, a slow client beside wired traffic, a
recording of the air.

### The freeze, and the return that did not come

Two times out of two, a full reset with the WED attached froze the router. Seven full resets
without a WED went through in the same two trials. That is no clean comparison: without a WED
mt76 also uses the chip's second PCIe port, and message interrupts instead of a line.

| | First, 14:47 | Second, 17:48 |
|---|---|---|
| Before it | a small reset had failed, WiFi sent nothing | healthy: the phone connected for 993 s, all rings moved, no traffic, no entry |
| Code | 0021 to 0027 | with the order and the waits of "Full reset" below |
| Last line | `indicated firmware crash, attempting recovery` | not known. Each restart writes over the record in the memory |
| Afterwards | the watchdog restarted it, stock came back | **stock did not come back** |

The second one, from the log of the test, the link of the network cable, and the record in the
memory:

- 17:47:59.6 the `7`. From then on SSH, `iw` and `ethtool` gave nothing.
- 17:49:25.6, 86.0 s later, the link goes away: the watchdog. It needs 30 s, so the router fed it
  until about 55 s after the `7`, and stood still between 55 and 61 s. **It did not die at
  once.** An oops or a panic is unlikely: the kernel would have restarted a second later, and
  the old record of a panic was unchanged.
- Then ten starts. The first ended after 76.4 s, the next three took 221.6 s together, the
  fifth and sixth 148.0 s, the seventh and eighth 74.0 s each. **In four of the ten, the 2nd,
  3rd, 5th and 9th, the link did not come up at all.** In the tenth, from 18:00:33.6, the link
  stays up, and not one packet comes.
- 18:12:49 the owner pulls the plug. Stock is back at once.
- The record in the memory outlived this short cut. It is of the tenth start: **stock's kernel,
  from bank 2, 675 to 730 s old. So the boot guard and the way back worked, and stock could
  not start.** That stock also ran in the other nine is very likely, not recorded.
- It hung in loading its WiFi driver, which comes before its Ethernet. The MT7916 was found on
  the bus and its config space answered, but none of its registers did: 29 lines `pbus timeout
  interrupt ERR ADDR=...` every 1.4 to 2.5 s, 16 of them for 0xfe260, a register of the
  chip's own bus. The reads gave deadbeef, which is what stock's bus timeout puts there.
- **Each access to the dead chip cost 1.07 s, writes too.** That is the time of stock's bus timeout.
- Stock's kernel writes the reset lines of both PCIe ports at every start, by its code. That did
  not bring the chip back.

**So** a freeze like this can leave the WiFi chip or its PCIe port in a state that a restart by
the watchdog does not end. Cutting the power does. Not known: why the first freeze came back at
once, and why the tenth start did not end like the nine before.

### What is known of the cause

**Confirmed**, in the code or in a register read on the router:

- **mt76 did not give up.** It loads the firmware ten times, 5 to 7 s each. After the tenth it
  restarted mac80211 all the same, whose first command failed and asked for the next full
  reset, and so on without end. So the chip was reset again and again, all the time the
  router still lived. The same after a WED that stayed busy: what this page said about one
  round and no more was wrong. The test on the PC did not show it, because its firmware always
  answered in the end. Now it does.
- **The WED asked the PCIe port for its interrupts during the reset of the chip.** The driver
  switched that off (0x57c = 0) and then reset the unit, and after such a reset 0x57c is
  0x1000 again, which is on.
- **The chip went into reset in its WED mode** (0xd7030 bit 1, two more registers and the flow
  control). In the seven good resets it was off.
- `ethtool -S` first reads registers of the radio (0x83001000 and up). The test asked for it right
  after the `7`. It has to wait until mt76 lets go of the chip, which is after ten rounds.

**Guesses**, with how likely each seems:

| | Guess | |
|---|---|---|
| 1 | after the reset of the unit and of the chip the firmware gave no answer, round after round. Nobody knows why | 50 to 60 % |
| 2 | in the end a CPU read a register of the chip that had no firmware, perhaps for `ethtool`, and never got an answer | 25 to 30 % |
| 3 | the chip's bus was dead from the first second, each access took long, and the watchdog starved | 20 to 25 % |
| 4 | one of the many resets killed the chip | 15 to 20 % |
| 5 | the WED mode that was still on is the reason for 1 | 15 to 20 % |
| 6 | the interrupt handler of the PCIe port took the WED's interrupts, or never came to rest, see below | 5 to 10 % |
| 7 | the crash dump, which reads the chip's memory before the reset | below 5 % |
| | the first freeze: the WED or a CPU reached into the chip during its reset | about 60 % |

They do not exclude each other. All but one need a chip that is reset while the WED is attached,
or somebody who asks a chip that does not answer. 0029 takes both away. That is the reason
for it, not a proof of any of them. **The one is guess 6: 0029 did not take it away, it had an
opening of its own for it.** 0030 closes that, see "The interrupt line".

**Guess 6 in full.** With the WED the WiFi chip pulls the interrupt line of the PCIe port (INTx).
Two are on that line: the WED, which asks the port by itself and takes the interrupt away, and
the handler of the port in Linux, which has nobody to call. When the WED is off and the chip
still pulls, the handler clears the port's status, the status comes back, and one processor does
nothing else any more. Confirmed: the handler is there and open, and calls nobody (read in the
code), and a line that is pulled and that nobody serves does not come to rest (seen in an
emulator with our kernel, 2026-12-27). Guess: that the port of the EN7523 brings its status back.
In the full reset of the two trials the chip's own mask was 0 before the WED went off, so there
it needs a chip that does not obey. That is why it stays at 5 to 10 %.

**What does not help:** the order of our writes alone, one round instead of ten alone, leaving
out the crash dump, and stock's bus timeout: stock had it on and still did not start.

### After the second trial

Changed since then, tested on the PC only, **none of it has run on the router**:

- The marks of RED are sent again after every reset and every start of WiFi. See "The waiting
  time".
- 0028 does not wait for an answer any more, see "Clients after a full reset".
- `txinfo` shows the registers of a WED that stays busy.
- When a band does not start after a full reset, its flows no longer wait for ever.
- **With the WED attached there is no full reset any more** (0029), see "When the chip does not
  answer".
- **From the moment the chip counts as lost no interrupt is left that nobody serves** (0030), see "The
  interrupt line".
- The unit's polling of the PCIe port is off for good after the unit has been reset.
- One line at the start: `bus timeout 1fb00060 is ..., only read`. Stock writes 0x10000000 and
  then 0x50000000 there, or 0x04000000 and 0x44000000 when bit 9 of 0x1fb00284 is set, and an
  access to a dead chip then ends after 1.07 s with deadbeef. **We never write it.** The value
  may be left over from stock after a warm restart, so it has to be read after a power cut too.

## Resets of the WiFi chip

`tests/wed-driver/reset.c` runs the real functions of mt76 and of the WED driver against a
made-up WED and chip. The code of the first trial fails there in the same way in the small
reset, the code since then passes. The freeze does not show there.

| What asks for a reset | Without the WED | With the WED attached |
|---|---|---|
| the firmware, for a small reset, or `1` | small reset | small reset |
| a crash of the firmware (its watchdog), or `8` | full reset | **the chip is given up** |
| a command without an answer after 2 to 5 s | full reset | **given up** |
| a command in the middle of a small reset, which is refused | full reset | **given up** |
| a step of a small reset that takes longer than 30 s | full reset | **given up** |
| firmware that does not start or stop | the start fails, tried again without a WED | **given up**, no second start |
| `7` | full reset | **an error** |

### Small reset

**Cause, confirmed** in the code, in the registers read on the router, and in the test:
there are two rings, from the CPU into the WED (0x300, memory of mt76) and from the WED to
the chip (0x600, memory of the WED driver). The driver wrote the address of the second one
into both. At the first start mt76 sets up its ring afterwards, and nothing happens. In a
small reset mt76 comes first. After it `WED from CPU 1` had 89ce8000, the same as
`WED to chip 1`, before it 8aec8000. The WED then reads what it has written itself. The
fault comes from the driver this one is based on.

**Repair** (0023): the driver leaves 0x300 alone. **Confirmed on the router** in the second
trial, 6 of 6 without and 3 of 3 with flows, and some more without traffic. A small reset with
a WED takes about 0.05 s, with flows 0.09 s.

**A small reset that fails half way.** Until 0029 mt76 went on to the full one by itself. It
switched NAPI on again first, which asks the chip for the indices of its rings. Now it is given
up before that. The strict rule of mt76 stays: a command that comes in the 50 ms of a small
reset is refused, and since nobody knows what the firmware would have done with it, only a new
start of the firmware helps. With the WED that means WiFi off. It did not happen in any of the
small resets with the WED on the router (nine and some more), but commands are rare there.

**Should the command wait until the small reset is over? No** (read in the code, 2026-12-27).
Many commands are sent by somebody who holds the lock of mt76, or by its regular work. The reset
needs that lock and waits for the end of that work. So the command would hold up the reset it waits
for, up to the limit of 30 s, and then the chip is given up all the same. It would need another
order of the locks in all of mt76. And it does not help the command that was already on its way when
the reset began: nobody knows whether the firmware has carried it out. So this limit stays. It costs
WiFi until the next restart and is no freeze. In the log there is `small reset begins` and right
after it `WiFi is off until the router is restarted: a command was lost` or `no answer to a command`.

### Full reset

**Without the WED it works.** With it, only for a trial, see "The reset for a trial" below.

After the first freeze 0023 and 0024 took away what could do it by reading the code. **It
froze again with all of this:**

| What could reach the chip while it is in reset, or before it has its firmware | Now |
|---|---|
| The WED asks the chip and the PCIe port by itself (agents, polling) | off, and waited for, before the reset |
| The WED still had packets on the way (left by the small reset) | its DMA and the one of the chip stop first. The unit is reset too |
| The driver wrote the chip's interrupt mask (0xd7204) right after the reset | not before the rings are set up again |
| An interrupt that nobody clears | the line is off from before the reset until the WED starts again |
| The hardware NAT sent before the chip had its firmware | it has to wait until the firmware is loaded |

#### The reset for a trial

Nobody needs it for daily use. It is there to find the cause one day, and it cannot be switched on
by accident: no parameter, no number, but a whole sentence, valid for one minute and one `7`.
`device/check-image.sh` refuses an image with a script that has it.

    echo "one full reset with the WED attached, the router may stop" >$D/wed_reset_trial
    echo 7 >$D/sys_recovery

New against the second trial: one round and no more, no restart of mac80211 when it fails, the
chip leaves its WED mode first, and the polling is off. Before the reset of the chip and before
the firmware is loaded, the kernel log goes into the memory for the last panic
(`/sys/fs/pstore/dmesg-ramoops-*` in stock, last line `WED trial: ...`). Unlike the console log it
is not written over by the next start. There is room for two. No flash is written: the memory is
the only place that the kernel has for it.

Each step writes a line, `mt7915e ...: reset with WED: ...` or `airoha-wed ...: full reset:
...`. In the second trial they were lost: nobody recorded the serial console, and each
restart writes over the record in the memory. With a recording the last line says where it
stopped:

| Last line | It stopped while |
|---|---|
| `indicated firmware crash, attempting recovery` | mt76 copies the memory of the firmware for the crash log. The reset has not begun |
| `full reset begins` | the entries leave the packet engine, and the DMA of the WED stops |
| `no flows, DMA of the WED is off` | the DMA of the chip stops. The first access to the chip |
| `DMA of the chip is off` | the WED driver resets the DMA of its unit |
| `flows, DMA and interrupts are off` | the agents and the polling stop, and the unit is reset |
| `the unit is idle and reset` | mt76 cleans up its rings. Nothing uses the chip there |
| `the chip goes into reset` | the reset itself |
| `the chip is out of reset` | the first writes to the chip after it, for its rings |
| `the rings are set` | the WED starts, with its interrupts and agents, and the DMA of the chip |
| `DMA and interrupts are on` | the firmware is loaded |
| `the firmware is loaded` | the chip is set up, then the hardware NAT may send |
| `full reset done` | mac80211 adds the networks and clients |

`the unit is idle and reset` is followed by `the chip is out of its WED mode` since 0029.

A small reset has four: `small reset begins`, `the rings are set`, `DMA and interrupts are
on`, `small reset done`. Without a WED there are none.

### When the chip does not answer

Only with the WED attached, and only since 0029, in this order since 0030. **Shown on the PC,
never seen on the router.**

**At once**, where the fault is seen, also in an interrupt: the chip counts as lost. The interrupt
line of the PCIe port is off at the interrupt controller, the interrupts of the WED are off, no new
connection goes into the hardware, commands to the firmware end with an error and do not wait.

**Then**, in the work that would have done the reset, or at the end of a start that has failed:

1. both PCIe functions of the chip lose their interrupt and the bus mastering, in their config
   space, which still answered on the dead chip. From here the chip cannot write to memory.
2. the connections to WiFi leave the packet engine, the WED and the WDMA stop, by their own
   registers. The unit is not reset: it may still wait for an answer of the chip.
3. one line in the log, `WiFi is off until the router is restarted: ... with the WED attached`,
   and the system gets an event (`MT7915_CHIP=lost`).
4. only now the packets that were on their way are freed.
5. the interfaces go down.

No reset of the chip, no new start of mac80211, no interrupt mask is written.

**Every way to the chip, and what closes it:**

| Way | Closed by |
|---|---|
| registers through `mdev->bus`: the regular work (every 0.1 s), survey, `ethtool -S`, `iw`, the clock of the chip, LED, temperature limits, `regidx` in debugfs, the interrupt handler and its tasklet | the functions in mmio.c. Reads give 0 |
| indices of the rings: sending, NAPI, the queue page in debugfs | `Q_READ` and `Q_WRITE` in dma.h. Reads give a value beyond the ring, which mt76 takes for "nothing new" |
| the rings of the NPU (`mt76_dma_sync_idx`), which are written directly | not closed. There is no NPU driver in the image, so no such ring |
| the second PCIe function, read directly when the driver loads (`mt7915_pci_get_hif2`) | only without a WED, and a lost chip is refused before that |
| copying the chip's memory for a crash dump | closed in mmio.c, and no dump is started. So there is no crash dump with the WED |
| commands to the firmware: temperature and hwmon, keys, clients, beacons, scans, `wifi up` and `wifi down` | an error at once, `bus_hung` in mcu.c |
| `sys_recovery` | an error for each number, reading it still works |
| the WED driver: interrupt mask, both setups of its rings, `txinfo` | one function each for reading and writing, which looks before each access |
| the WED itself: interrupts of the PCIe port, its rings in the chip | polling, agents and DMA are off |
| the interrupt line | off at the interrupt controller at once, and in the chip's config space in step 1, see "The interrupt line" |
| `wifi up` | an error. `wifi down` goes through without waiting |
| `rmmod mt7915e` | does not stop the firmware, takes the bus mastering first |
| `modprobe mt7915e` after that | refused: the PCI device keeps a mark. So also no second start without the WED |
| `reboot` | mt76 has nothing to do there, so it does not touch the chip (read in the code) |

**What is left:**

- **An endless interrupt before the loss is noticed.** Both locks act only when the driver has
  marked the chip as lost, and mostly it is a command without an answer that finds that out. Seen in an
  emulator with a copy of the lock: the line went off after 0.5 s in 15 of 16 runs, and never by itself in 5
  of 5 when the waiting program was tied to the busy processor. Without any command nobody notices. A
  chip that crashes by `8` probably still answers on the bus, and then the WED goes on taking its
  interrupts away (guess). It needs a chip that is dead on the bus. To keep the port's line off the
  whole time a WED is attached would close this, but nobody knows whether the WED relies on the port's
  handler. That needs a trial of its own.
- The second PCIe function has its own line (SPI 39). It has only the switch in config space, set while
  the chip is healthy. mt76 does not open its interrupts with a WED.

- The access that finds the chip dead, and those until then. A dead chip shows by a command
  without an answer, after 2 to 5 s. Until then mt76 reads registers every 0.1 s.
  When the chip crashes in such a way that even its registers do not answer, the router can
  still stop here. A crash of the firmware alone is not such a case: the chip says so by an
  interrupt (guess, to be seen in the third trial).
- An access that is under way on the other CPU in that moment.
- `lspci -xxx` and writing to `/sys/bus/pci` by hand: config space. Removing the PCI device
  there and looking for it again forgets the mark. Do not.
- Whether the chip obeys when its interrupt is switched off in config space is not known. Until
  2026-12-27 this page said that it does not matter because nobody listens. **That was wrong**: the
  handler of the PCIe port listens. It does not matter since 0030, because the line is off at
  the interrupt controller too.
- When the WED itself still waits for the chip, it is left as it is, and its memory stays reserved
  (`the unit is still at work`).

#### The interrupt line

**With 0029 there was a moment in which the chip could pull its line and only the handler of the
PCIe port was left** (guess 6 has what follows from that). Found by reading and shown on the PC,
not seen on the router: the WED went off first, and the chip's interrupt only after that, up to 1.5 s
later. The chip's own mask was still open, because nobody writes to a lost chip. Now there are two
locks, and each does alone (tests/wed-driver takes the other one out):

1. **The line of the port at the interrupt controller**, at once. It needs nothing from the chip and
   nothing from the PCIe port. With the WED nobody else is on this line. The other port has
   its own, and stays as it is. It is never opened again after a loss: only the next start of
   the router does, with everything else. A plain `disable_irq_nosync()` does **not** do it for a
   line like this, it only leaves a note, and the handler of the port does not read it. It needs
   `IRQ_DISABLE_UNLAZY` first. Both were seen in the emulator (`tests/wed-vm.sh`): about 100,000
   calls of the handler in the second after the plain one, none after ours.
2. **The interrupt of the chip in its config space**, while the WED still listens.

The mask of the port (0x420) was not taken for the first one: the WED reads the same registers, and it
covers only one of the reasons why the port can pull the line.

Three more moments of the same kind, closed as well:

- at every start with the WED mt76 wrote the interrupt mask of the chip before the WED listened. The
  WED writes the same value itself a moment later, so mt76 leaves it alone.
- with a WED nobody serves the second PCIe function of the chip, which has a line of its own. Its
  interrupt is off now, and on again when the driver starts without a WED.
- in the full reset for a trial the line is off as long as the agents are.

When the WED driver does not find the line of the port, it does not attach (`no interrupt line of
the PCIe port`), and WiFi runs without the WED.

#### What the user gets

WiFi is gone, the cables go on. The service `mt41p-wed` hears the event and writes both switches off,
with a line in `/etc/mt41p-wed.log`. So the next start has WiFi without the WED, and the same cannot
come again and again.

**Also when the chip is lost during the start of the driver** (0030). Before, there was no event in
that case, and once our image keeps its settings every start would have been without WiFi, for ever.
A second way is there in case the event is missed: the WED driver has a parameter that can only be
read, `/sys/module/airoha_wed/parameters/chip_lost`, and the service looks at it ten minutes after the
start and when the router shuts down. When the router is switched off or hangs before that, the
marks of the service count: after a hang, or after the third power cut in a row, the WED is off as
well.

**Why the driver does not try once more without the WED by itself:** the first step of such a start
is a reset of a chip that does not answer, right after the WED was attached. That is the
pattern of both freezes. One start of the router without WiFi is the smaller price.

**A restart by itself is there and is off.** With `echo on >/etc/mt41p-wed-restart` the service
restarts the router once, not in its first hour. Off for two reasons:

- Nobody has seen that a restart without a power cut brings a crashed chip back. After the second
  freeze it did not, and stock then hung for as long as the power was on, cables and all. A
  router without WiFi is better than that. Step 7 of the next trial shows it for a crash of
  the firmware.
- A restart may lead to stock. The service asks `boot-guard settled` and does nothing as long as
  that says no. An image that cannot write the flash always says no. **One that can, like the
  installed one since 2026-12-29, says yes after a good start: with it the switch has an effect.**


### Clients after a full reset

**Seen on the router**, also with OpenWrt's own mt76: after a full reset the phone stayed
connected without data. With much data before the reset for more than 75 s. When the reset
came 7 s after joining, the data came back.

**Confirmed in the code:** the chip counts the packet numbers of the encryption itself. A
full reset loads the firmware anew, the count begins with 0, and the keys stay the same. A
client drops all packets with a number that is not above the last one, and its radio still
acknowledges them. The broadcasts of a network have the same fault. And one number is used
twice with one key, which the encryption must never do.

**Repair** (0028): the chip goes on with a number that is above any used one, the seconds
since the start times 2^21. No client has to join again.

**Confirmed on the router**, without a WED: 4 of 4 full resets, three of them in the middle of
a download of 900 MB. The phone stayed connected, the data went on, the checksums were right.
On the PC also for both bands and the broadcasts. So the reason above is very likely the right
one. Nobody has read the number itself in the chip or in the air.

**Changed since then, PC only:** mt76 no longer waits for the firmware's answer to this
command. It takes a missing answer for a firmware that hangs and starts a full reset, which
sends the same command again, and so on without end (1000 rounds in a test, with the group key
alone, so also without a client). It never came to that on the router. The next command that
does wait finds a firmware that hangs.

A small reset keeps the records in the chip. 0028 does nothing there.

## The waiting time

**With the WED and one client a `ping` beside a download takes 45 to 46 ms** (second trial, once
84. The first had 42 to 51). Without flows in hardware it takes 12 to 15 ms. The download has about
500 Mbit/s in both cases. **Nothing in our driver limits what waits in the chip.** A limit is open
work, and it needs a source that we may use.

**The calculation.** A packet of 1514 bytes at 500 Mbit/s takes 24.2 µs. 12 to 15 ms are
500 to 620 packets, which is what mac80211 lets into the chip. 42 to 51 ms are 1700 to 2100.
mac80211 does not see the packets of the hardware NAT. Only the pool of the WED holds them
back, 4096 packets. About 1023 empty buffers of it lie in each of the two rings of the WDMA.
That leaves 2050 to 3070. No other place on the way fits:

| Full place | Packets | 500 Mbit/s | 300 | 100 |
|---|---|---|---|---|
| the whole pool | 4096 | 99 ms | 165 | 496 |
| pool without both rings of the WDMA | 2050 | 50 ms | 83 | 248 |
| ring of the WDMA | 1024 | 25 ms | 41 | 124 |
| packet buffer of the Ethernet driver | 108 | 2.6 ms | 4.4 | 13 |

So the packets wait in the chip and in the ring in front of it (likely, from the numbers).

The chip can drop packets early when too many wait (RED). mt76 switches that on with a WED. It
does not help here: with one client the `ping` beside a download was 45 to 46 ms with it on
(measured in the second trial). With several clients it was not measured.

mt76 sends the marks of RED once, when the firmware starts. Whether a small reset takes them away
was not measured. **Since the second trial, PC only:** mt76 sends them again at the end of each
small reset, and each time a band starts, that is also after a full reset and after `wifi up`.
Without a WED nothing is sent.

`error status 00040000` (RX_DRV_COHERENT) is counted now and no longer printed. Stock prints
it only at a higher log level, and `mtk_wed.c` does not take it for an error on this version.
Guess: the ring from the WDMA is full, because the cable is faster than WiFi. The first line
of `txinfo` has a count for each status bit.

## Switches

| Switch | What | From when |
|---|---|---|
| `echo on >/etc/mt41p-wed` | the MT7916 sends through the WED | the next restart |
| `echo on >/etc/mt41p-wed-flows` | the hardware NAT may send to WiFi | at once, with `/etc/init.d/mt41p-wed start` |

Both are `on` in the image since 2026-12-29, and an upgrade keeps them.
The second needs the first, and the hardware NAT itself. After a hang, or the third
power cut in a row, `/etc/init.d/mt41p-wed` writes both off.

An image with read-only flash forgets both files at a restart, and the restart
leads to stock anyway. There the first switch has to be set by hand, step 3 below.

A third file, `/etc/mt41p-wed-restart`, is for a restart by itself after a crash of the WiFi chip,
see "When the chip does not answer". It works only with an image that can write the boot flags, as
the release can. Leave it off: nobody has seen yet that a restart brings a crashed chip back.

### With both off, compared with an image without these patches

Confirmed on the PC:

- Kernel: only the objects of the Airoha Ethernet driver differ, and there is one
  new object of 12 bytes. 1,962 bytes more code and constants. With 0021 alone three
  functions differ: `airoha_fe_init`, `airoha_fe_set_pse_oq_rsv`, and a line number
  in `airoha_dev_xmit`.
- The entries for connections by wire are the same, word for word (KUnit).
- Device tree: the two WED nodes are new, all else is the same.
- Root file system: new are `airoha-wed.ko`, which nothing loads,
  `/etc/init.d/mt41p-wed`, which writes nothing, and since 0029 `/etc/hotplug.d/pci/50-mt41p-wed`,
  which waits for an event that only comes with the WED. `mt76.ko`, `mt76-connac-lib.ko` and
  `mt7915e.ko` differ, all other modules are identical. No setting differs, only
  names of versions.
- WiFi loads when `airoha-wed.ko` is missing, with the switches on or off
  (the image's own kernel and modules in an emulator, without a WiFi chip).

**Not the same as before**, even with both off:

- the packet buffer (0021). By wire it made no difference that can be measured, neither better
  nor worse: the image with it against the one of the same morning without, see "Hardware
  NAT" in [board-facts.md](board-facts.md).
- mt76 is compiled with its WED part. Nobody has compared its speed with the old one side by
  side. A routed WiFi download did 474 to 496 Mbit/s at 66 to 68 % CPU in the two trials.
- a full reset of the WiFi chip (0025, 0028) and a firewall reload (0026).
- each new or ended connection in the hardware NAT, by wire too, is looked up under a
  lock (0027).
- when the WiFi chip does not start, mt76 stops it and cleans up.

`device/check-image.sh` refuses an image that has one of the switches on: as a file,
as a module option, or as `ppe_wifi` or `wed_enable` in the boot arguments of the
device tree or the kernel.

## Registers: where we differ from stock

All addresses and start values were compared with the machine code of stock's
`mt_whnat`. The rings, the buffer manager, interrupts and the places of the WDMA are the
same. The rest, for the second unit (0x1fa03000), which has the MT7916:

| Register | Stock | Ours | Why |
|---|---|---|---|
| WED 0x080, 0x088, the pool | 7168 buffers, tokens 1024 to 8191 | 4096, tokens 4096 to 8191 | mt76 keeps the first 4096 for the CPU |
| WED 0x580, base of the chip | 0x202d7000 | 0x220d7000 | Linux gives the chip another window |
| WED 0x518 bit 31 | not written | set. The router read back 0 | as in `mtk_wed.c` |
| WED 0x57c | not written | 0x1000 | as in the public driver |
| WED 0x564, 0x584, 0x588 | not written | 0x04200424, 0x02040200, 0x04000300 | as in the public driver: where chip and PCIe port have their registers |
| WED 0x20c, at a reset | 0x3 | 0xf | all four rings, as in `mtk_wed.c` |
| Length of the descriptor in front of a packet | 128 | 76 | it is mt76's |

On the router 0x57c, 0x564, 0x584 and 0x588 had our values already after the reset, before
the first write (measured). So writing them changes nothing.

Where we follow stock and not the public driver: WED 0xa04 = 0x00210020 (bits 23
and 24 off), 0x28 = 0x006f0013, 0x210 not written, bit 23 of 0x420 in the PCIe port
not touched. The reasons are in the text of patch 0023. The control word of each
packet buffer has bit 14 for the last part and room for 1900 bytes, as in stock:
0x004c476c, with our 76 bytes in front. The public driver and `mtk_wed.c` have bit 15
and 1972 bytes (0x004c87b4). `tests/wed-driver` checks the word. Two registers of the MT7916
(0x2bc bits 16 to 23, and 0xd7038) are written as in stock, their meaning is unknown.

`/sys/kernel/debug/wed1/txinfo` shows the registers, and for those in question the
value from before our first write.

## Risks

- **The WED and the WDMA write to memory by themselves.** Reported: a wrong address
  restarted another router without a word. The boot guard and the watchdog bring
  stock back.
- **A crash of the WiFi chip.** Without the WED mt76 resets the chip and WiFi is back after some
  seconds. With it WiFi stays off until a restart (0029, PC only). Until that has been seen on
  the router, take it that a crash can still stop everything, and that stock may then not start
  until the power is cut. The switches stay off.
- **mt76 now gives the chip up for things that a full reset would have repaired**, for example one
  command that took longer than 5 s. None of our logs has such a line with a normal start.
- **A packet for the wrong client.** That is what the rule for the numbers and the
  flush are for. Tested against a made-up packet engine only.
- **A packet without encryption** to a client that has just come back. The minute of
  rest is for that, see "Numbers of the clients". It would only fail with a packet
  that waits longer than a minute.
- A client that comes back within a minute, again and again, uses up numbers for good, see
  there. Then new clients stay with the CPU, nothing else happens.
- The flush relies on bit 31 of the PPE's control register to show that it is busy. On the
  router no flush failed, so it is not stuck at 1. That it shows the end is a guess.
- A slow or sleeping client: packets go past the queues of mac80211 that share the
  air fairly. They may also fill the packet buffer that the wire uses, and wired
  connections would lose packets (guess). A possible
  cause is **confirmed in the code**: the Ethernet driver holds back every channel by
  looking at queue 0 of the LAN and the WAN port (0x1fb501b0 and 0x1fb521b0,
  `airoha_fe_init()`). Connections to WiFi use channels 6 to 9 and go to port 3,
  which nobody looks at. In stock's modules no write to these registers was found, so
  what stock does here is unknown. Not changed and not measured.
- 0021 changes what all traffic uses. The comparison by wire found no harm and no gain.
- 8 MiB more memory while the WED is attached, and 4096 instead of 8192 buffers for
  what the CPU sends to WiFi.

## Unproven

- What froze the router, and what state the WiFi chip or its PCIe port was left in. Guesses are
  under "What is known of the cause".
- **All of 0029 and 0030.** That a crash of the firmware ends with WiFi off and the cables alive,
  that a restart afterwards gives a working chip, and that packets for WiFi which are stuck in front
  of the stopped WDMA do not slow the cables down.
- That an interrupt which nobody serves comes back without end on the real PCIe port. The emulator
  has the processor and the interrupt controller of the kind, and another device on the line.
- That the chip says by itself that its firmware has crashed. Read in the code: mt76 switches this
  interrupt on only with a `7` or after a full reset, never at a normal start. What the chip has by
  itself is not known. Without it a crash shows only when somebody sends a command. The regular
  work of mt76 only reads registers.
- **What has changed in 0023, 0024 and 0028 since the second trial**, see there. Also 0025,
  which only matters with several clients.
- Whether a small reset takes the marks of RED away.
- The waiting time with several clients, with a slow one, and on 2.4 GHz.
- After a small reset without traffic `txinfo` of the second trial has an index of the WDMA's
  ring in the WED where it was before the reset (`WED from WDMA 1`, dma 205), when flows had
  run before. The WDMA itself is back at 0, and later downloads ran. What it means is
  not known.
- That the minute of rest for a number is enough, and that it is needed at all.
- That the firmware answers with an error when it does not take a key or a packet number.
  If it only reports a status, mt76 does not see it.
- A rare case in 0025: a client that joins just while its band waits after a full reset. Its
  first record in the chip is left over, with the old number of the network in it. Plain mt76
  does the same. See the text of the patch.
- `tests/wed-stations` lets a second thread hand out a connection at every place of
  seven operations (a new key, a client that leaves, moves, and so on), and runs clients
  that come and go by chance. Not tested: a processor that writes in another order than
  the program says, and other pairs of operations at the same moment.
- `tests/wed-driver/reset.c` shows that all is off before the chip goes into reset, and that
  each packet arrives once after it. It also loses the chip at every single access to a register
  of the chip and the WED, in seven situations, and looks that no access to the chip follows, and
  that there is no moment with an interrupt that nobody serves. Not tested: two processors that
  switch the port's line at the same time. Its
  WED and chip are made up from what the registers are said to do. It cannot show that the real
  ones become idle.
- Two checks in 0025, for a TWT agreement and for a WDS number, were only read. No test
  runs them.
- What the chip reserves in its packet buffer by itself.
- IPv6 entries: stock uses 64 bytes each, ours have 80. Not tried by wire either.
- Whether the MT7916 drops packets with an old or empty client number.
- How long a flush takes. Estimate: 10 to 20 ms, up to 0.3 s when it fails.

## Sources and licences

| Source | Author | Licence | Used for |
|---|---|---|---|
| [airoha_kernel](https://github.com/Sirherobrine23/airoha_kernel) 2e451b23c792 | Matheus Sampaio Queiroga | GPL-2.0-only | 0021 |
| airoha_kernel 036cd1838913 | Matheus Sampaio Queiroga | GPL-2.0-only | the WiFi entry in 0022 |
| airoha_kernel 5b710836d783 | Matheus Sampaio Queiroga, based on `mtk_wed.c` by Felix Fietkau | GPL-2.0-only | the driver in 0023 |
| [mt76](https://github.com/Sirherobrine23/mt76) aeded7f471c0 | idiazraz, signed off by Matheus Sampaio Queiroga | BSD-3-Clause-Clear | the first mt76 patch in 0024 |

The rest is ours. Each patch says what was changed. No code or listing of stock's modules or of
the chip's firmware is in this repository.

Reported by two projects with the same two chips: WiFi download through the WED
works on the TP-Link EX530v
([laserbirdx](https://github.com/laserbirdx/tplink-ex530v-openwrt), 92 to 106 MB/s)
and the Skyworth GN630V ([idiazraz](https://github.com/idiazraz/gn630v-alphawrt)).

## The third trial, step by step

**Written for an image that keeps nothing. The release v2026.12.1 keeps its settings and stays
over restarts.** With it both switches stay on until you write `off` into both files, and stock
comes only with `boot-guard stock`.

What it has to show: that a crash of the WiFi chip with the WED attached costs WiFi and nothing
else. Steps 0 to 5 have passed in the second trial, but for the `8` in step 2. They come again,
shorter where nothing has changed, because 0029 has put a check in front of every access to the
chip, with and without the WED. The `8` in step 2 and steps 6 to 8 are new. Each step only when the
one before has passed.

**Left out on purpose:**

- **The full reset with the WED**, and its switch. See "Not in this trial" at the end.
- Unloading and loading `mt7915e` three times without and three times with the WED. That was meant
  to find out where the freeze comes from, so that the reset can be repaired. Nobody needs the
  reset any more, and each unloading with the WED has a risk of its own: it stops the firmware
  while the WED is still attached. Step 3 does it once, without a WED before it, as in the
  second trial, where it worked.

**Before it, and without it there is no trial with the WED:**

- **Two trials of the way back have passed on the router**, in the order below. U-Boot's variable
  `extra` with
  `module_blacklist=mt_whnat` keeps stock from loading its WiFi driver, so that stock starts with a
  dead chip too. `tools/try-image.sh` sets it in every try, and `tools/stock-wifi.sh`
  takes it out.
  Tried on the PC on 2026-12-27. On the author's router Trial A passed on 2026-12-28, and stock has
  come up with `extra` many times since. With a dead WiFi chip: never tried.
  1. Trial A: stock alone with `extra`, a healthy chip, nothing else changed. `notes/way-back.md`
     has it as commands. Every way back is such a start.
  2. Then one ordinary try of this image with the WED off, and the way back to stock with `extra`.
- **No WED on, and no crash on purpose, without `extra`.** Step 0 looks for it.
- **Take `extra` out only with a healthy chip**, with `tools/stock-wifi.sh on`, which asks for the
  plug first when the chip may be dead. A warm restart does not revive a dead chip.

**Also before it:**

- **The owner's yes for each step.** Fibre unplugged. With an image that cannot
  write the boot flags every restart leads back to stock, and no `boot-guard keep` before step 1 has
  passed. With the release only `boot-guard stock` leads back.
- **Somebody at the power plug the whole time**, also with `extra`. In four of the ten starts after
  the second freeze there was not even a link on the cable, and nobody knows why.
- **The log on the PC, live:** `cat /dev/kmsg` over SSH from a socket, into a file, from before
  step 1 on. Beside it a `ping` to the router with the time, five a second, into another file.
  A serial console with `dmesg -n 8` is better still. The record in the memory is no substitute:
  each restart writes over it.
- The image: `tools/try-image.sh --no-restart`, then **pull the plug and put it in again**: the
  chip is healthy for sure, and the bus timeout has its value from the boot loader and not from
  stock.
- One phone on 5 GHz with a password, next to the router. A computer on lan1, downloads
  through the router's NAT as in the trials.
- mt76's folder, and the values that `sys_recovery` takes:

      D=$(dirname $(ls /sys/kernel/debug/ieee80211/phy*/mt76/sys_recovery | head -1))
      cat $D/sys_recovery

- **How busy each processor is**, on the PC in the folder of this repository, with the command that
  reaches our image in the place of `backups/router/r`. It writes nothing and loads nothing.
  `tests/cpu-time.sh` is its test:

      backups/router/r "$(cat tools/cpu-time.sh)"           # 5 seconds
      backups/router/r "N=30; $(cat tools/cpu-time.sh)"     # 30 seconds

  This is the way to see an interrupt that does not come to rest (guess 6). The cables and the
  `ping` can go on beside it, on the other processor, and the hardware NAT needs none. **The sign:
  with nothing running, `irq` + `softirq` on one processor far above step 0, for example above 20.**
  Do not look at `idle`: in the emulator the sum was 57 to 61 in 6 of 7 measurements and 100 in one, while
  `idle` still said 40, and 100 in that one. It was 0 only when a program kept the same processor
  busy. The shares on the router can differ. `missing` near 100
  is a processor that stands still. `/proc/interrupts` does not show the line of a PCIe port.

**Always stop** when

- the router restarts by itself, or the `ping` by cable stops for more than 5 s. That ends the
  trial: no second try on the same day. The live log is what counts. For the rest:
  1. Take the time, and wait for stock. With `extra` it does not touch the chip. When it answers,
     read `/sys/fs/pstore/console-ramoops-0` into a file at once, before any other restart: each one
     writes over it.
  2. **No answer over the cable for five minutes: pull the plug, wait half a minute, plug it in.**
  3. In any case the plug for half a minute **with `extra` still set**, and only after that
     `tools/stock-wifi.sh on`.
- **a processor has the sign of an endless interrupt.** Take the 5 seconds twice. When it is the same,
  `boot-guard stock`, and write down in which step.
- the kernel log has `WARNING`, `BUG`, `Oops`, or a `timeout` that the step does not name,
- wired hardware NAT falls below 900 Mbit/s or loads the CPU, or GPIO 16 is not high.

Do not try register values on the router.

### 0. Start, both switches off

**Steps 0 and 1 have to fit into ten minutes.** Without `boot-guard keep` the router goes back to stock 600 s
after its start, and `keep` comes only at the end of step 1.

- [ ] `grep -c module_blacklist=mt_whnat /proc/cmdline`: 1. If not: stop, no step of this trial without it.
- [ ] `ls /etc/mt41p-wed*`: nothing. `lsmod | grep wed`: nothing.
      `cat /sys/module/mt7915e/parameters/wed_enable`: N.
      `cat /sys/module/airoha_eth/parameters/ppe_wifi`: N. The same place, `ppe`: Y.
- [ ] `boot-guard settled; echo $?`: 1 with an image that cannot write the flash, 0 with one that can
      once `boot-guard status` says "works and stays".
- [ ] Wired NAT, one connection: 926 to 937 at 0 to 1 % CPU.
- [ ] A routed WiFi download of 300 MB: 474 to 496 at 66 to 68 % CPU, the checksum is right.
- [ ] `tools/cpu-time.sh` with nothing running, and once during the WiFi download. **These are the
      numbers to compare with later.**
- **Stop** when WiFi is missing, or more than 10 % slower than this.

### 1. Small reset, no WED

- [ ] A routed download with a checksum. In the middle of it `echo 1 >$D/sys_recovery`.
- [ ] **To be seen:** the download goes on, the checksum is right. The phone does not join
      again (`logread`). No line with `reset with WED`, no `chip full reset`.
- [ ] Once more without traffic. Then `boot-guard keep`.
- **Stop** when there is no data 30 s after it.

### 2. A crash of the firmware and full resets, no WED

Here and not later, before any WED has been attached. Neither trial had an `8`, only `1` and `7`.
Without one here the first real crash of the chip's firmware on this router would be that of step 7,
with the WED, the flows and wired NAT all running. When it goes wrong here, the WED is not to blame.
It also shows that without the WED mt76 still repairs itself, and it is new that mt76 does not wait
for the answer to the packet number (0028).

First the `8`, **before any `7`**: a `7` switches on the interrupt by which the chip reports a crash,
and so does the full reset that repairs the first `8` (read in the code). In step 7 it is very likely
off again, because the driver is loaded anew before that and resets the chip.

- [ ] `wed_enable`: N. `ls $D/wed_reset_trial`: not there. `lsmod | grep wed`: nothing. Then at
      least 100 MB to the phone, and let the download go on.
- [ ] `echo 8 >$D/sys_recovery`, and note the time.
- [ ] **To be seen:** within some seconds one of these two lines. **Write down which, and after how
      long**, it is what step 7 has to expect:
      `Message ... timeout`: a command got no answer. Expected, from reading the code.
      `indicated firmware crash, attempting recovery`: the chip has said it by itself.
- [ ] **No line after 15 s?** Then nobody has sent a command. Ask for the temperature once, that is one
      that waits for an answer: `cat /sys/class/hwmon/hwmon*/temp1_input`. It takes some seconds and
      ends with an error, that is expected here.
- [ ] Then the firmware is loaded again, and WiFi is back: the phone has data without joining again.
      The download may break off, it stood still too long. No `chip full reset failed`.
- [ ] `tools/cpu-time.sh`, with nothing running: as in step 0.
- [ ] Five minutes later the same `8` once more. Now the chip should report it: `indicated firmware
      crash`.
- **Stop** when WiFi is not back after 60 s, when the `ping` by cable has a gap, or when the load does
  not go back. Then nothing with the WED on this day. No line at all, after the temperature either,
  means that `8` does not crash this firmware: go on, but then step 7 cannot show anything. Leave it out
  and say so.

Then the `7`:

- [ ] `echo 7 >$D/sys_recovery` in the middle of a download with a checksum.
- [ ] **To be seen:** the chip is back after about 4 s. The download goes on, the checksum is
      right, and the phone does **not join again**: `iw dev <name> station dump`, `connected
      time` goes on. **One** line `indicated firmware crash` for each `7`.
- [ ] Once more.
- **Stop** when WiFi does not come back, or when one `7` leads to a second reset.

The packet number itself is not read. The register for it (0x820c6000) is a guess from stock's
module, mt76's table for this chip does not have it, and so a read would go through a window that is
moved for it. Nobody knows what the chip does then. The data that goes on is enough.

### 3. Small reset, WED attached, no flows

Attach by hand. An image that cannot write the flash keeps no settings, and with the release this is
the way to know when it happens:

    wifi down
    echo on >/etc/mt41p-wed
    /etc/init.d/mt41p-wed boot
    rmmod mt7915e && modprobe mt7915e
    wifi up
    /etc/init.d/firewall reload

`$D` has another name after this. The reload is for the case that the WiFi interfaces have
new names now (guess). **From here on a crash of the chip's firmware ends WiFi until the next
restart.** If that happens before step 7, go on there with "To be seen".

- [ ] `dmesg | grep -i wed`: `attached to ...`. Not `not attached`, not `no start with WED`.
      `wed_enable`: Y. `ppe_wifi`: still N.
- [ ] **Write down** `bus timeout 1fb00060 is ..., only read`. This is the value after a power cut.
- [ ] `tools/cpu-time.sh` for 30 seconds, with nothing running, right after the WED was attached: as in
      step 0. `irq` + `softirq` on one processor far above it, for example above 20: stop.
- [ ] `cat /sys/module/airoha_wed/parameters/chip_lost`: N. `dmesg` has no `no interrupt line of the
      PCIe port`.
- [ ] `cat /sys/kernel/debug/wed1/txinfo` into a file, during a download. `flows allowed 1`.
      In its first line `00080000 1 times` is normal. `WED from CPU 1` and `WED to chip 1`
      have **different** bases, `WED to chip 1` and `chip 1` the same. `cpu` and `dma` move.
- [ ] `echo 1 >$D/sys_recovery` in the middle of a download with a checksum.
- [ ] **To be seen:** the four lines of the small reset, the last one `small reset done`. The
      download goes on, the checksum is right. No line `the marks of RED were not sent again`.
- [ ] `txinfo` again: `WED from CPU 0` and `1` have the **same bases as before the reset**, and
      still not those of `WED to chip`. `dma` follows `cpu`, also in `chip 1`.
- [ ] Twice more, one of them without traffic.
- **Stop** when no data comes for 30 s, when `dma` stays behind `cpu`, or when the two bases
  are the same. Keep the `txinfo` from before and after, and restart the router. Also stop when
  a small reset ends with `WiFi is off`: note the reason in that line. With `a command was lost`
  or `no answer to a command` right after `small reset begins` it is the known limit, see "Small
  reset", and no freeze. Then go on in step 7 with "To be seen", and with steps 3 to 5 another day.

### 4. Small reset with flows

    echo on >/etc/mt41p-wed-flows
    /etc/init.d/mt41p-wed start

- [ ] `ppe_wifi`: Y. A download: its entry in `/sys/kernel/debug/ppe/bind` has
      `ib2=00000263`, `WDMA 1` in `txinfo` moves, 7 to 12 % CPU.
- [ ] `tools/cpu-time.sh` for 30 seconds during a download: `irq` + `softirq` below the download of
      step 0. Then once with nothing running: as in step 0.
- [ ] 900 MB with a checksum. In the middle of it `echo 1 >$D/sys_recovery`.
- [ ] **To be seen:** the four lines. The entry is gone at once and back within some seconds,
      data comes, the checksum is right. CPU and speed are as before the reset.
- [ ] Twice more, one of them without traffic. Then 5 minutes of download.
- **Stop** as in step 3, and when the log has `PPE may still send`, `stays unused until a
  reset`, `is without a key`, `no flows in hardware`, or when an entry outlives its client.

### 5. The waiting time

Nothing limits it, so this only measures it again.

- [ ] 100 `ping` from the computer to the phone during a download with flows. The second trial had
      45 to 46 ms.
- [ ] A small reset, then the ping again: the same.
- [ ] `wifi down; wifi up`, then the ping again: the same.
- **Stop** when WiFi gets more than 10 % slower than in step 4, or when more than one ping in 100
  is lost.

### 6. `7` is an error

- [ ] `cat $D/sys_recovery`: has `With the WED attached 7 is an error, and 8 ends WiFi.`
- [ ] `echo 7 >$D/sys_recovery`: an error (`Not supported`). **Nothing in the log**, and the
      download that runs beside it does not stop.
- [ ] `ls $D/wed_reset_trial`: there. **Nothing is written into it in this trial.**
- **Stop** when the log has `full reset begins` or `the chip goes into reset`. Then do as after a
  freeze: watch the `ping`, and the hand is at the plug.

### 7. A crash of the firmware, WED attached, flows running

The real thing: `8` makes the chip's firmware stop. It costs WiFi until the next restart, so it
comes last. The hand is at the plug. **Only when the first `8` of step 2 has passed**, and with what
was written down there.

- [ ] `grep -c module_blacklist=mt_whnat /proc/cmdline`: 1.
- [ ] Running: the live log, the `ping` by cable, a download to the phone with flows
      (`ib2=00000263`), and one wired NAT connection.
- [ ] `tools/cpu-time.sh`, 5 seconds, with all of this running. Note the time.
- [ ] `echo 8 >$D/sys_recovery`, and **at once** `tools/cpu-time.sh` again.
- [ ] **To be seen within 15 seconds**, in this order:

      mt7915e ...: Message ........ (seq ..) timeout                       (only with `no answer`)
      mt7915e ...: no interrupt and no bus mastering any more, command register ....   (two lines)
      airoha-wed ...: the WiFi chip is lost: no flows any more, the unit is off
      mt7915e ...: WiFi is off until the router is restarted: no answer to a command with the WED attached
      mt41p-wed: the WiFi chip does not answer any more: WED is off

      The command registers have 0x400 and not 0x4. The reason can also be `a firmware crash`: then
      the chip has said it by itself. From reading the code `no answer to a command` is the
      one to expect, because the driver was loaded anew for the WED. Write it down.
- [ ] **Nothing after 15 s?** Then nobody has noticed the crash yet, because no command was sent. Ask for
      the temperature **once**: `cat /sys/class/hwmon/hwmon*/temp1_input`. **Nothing 30 s after that
      either:** write it down, with `cat $D/sys_recovery` and `tools/cpu-time.sh`, do nothing else to
      WiFi, and go to step 8. No second `8`. Then the trial has not shown a crash.
- [ ] **Not to be seen:** `full reset`, `the chip goes into reset`, a second line `WiFi is off`.
- [ ] `tools/cpu-time.sh` right after the lines, and once more after two minutes: `irq` +
      `softirq` as before the `8` with the same traffic by wire. **One processor far above that, for
      example by more than 20, has an interrupt that nobody serves**, also when the `ping` and the
      wired connection go on. Then both locks of 0030 have failed: note it, and go to step 8.
- [ ] **For two minutes touch nothing.** The `ping` by cable has no gap above 1 s. The wired
      connection runs on, 926 to 937 at 0 to 1 % CPU. That the router is there after two minutes
      is the point of the whole trial: in the second one it stood still after one.
- [ ] Then ask for everything that used to go to the chip, one after the other, with an eye on the
      `ping`. **Each must come back at once:**
      `cat $D/sys_recovery` (`The chip is lost`), `echo 1 >$D/sys_recovery` (error),
      `cat /sys/kernel/debug/wed1/txinfo` (`the WiFi chip is lost, only registers of the unit`),
      `iw dev`, `ethtool -S <WiFi interface>`, `cat /sys/class/hwmon/hwmon*/temp1_input` (an error
      for WiFi), the WiFi page of the web interface, `wifi up` (no network), `wifi down`.
- [ ] `cat /sys/kernel/debug/ppe/bind`: no entry with `ib2=00000263`. `cat /etc/mt41p-wed
      /etc/mt41p-wed-flows`: off and off. `cat /sys/module/airoha_wed/parameters/chip_lost`: Y.
      `/etc/mt41p-wed.log` has one line for it.
- [ ] Ten minutes of wired NAT, one connection and then eight: as in step 0. That shows that nothing
      is stuck behind the WED.
- **Stop** as above. When a command does not come back within 5 s but the `ping` goes on, write down
  which. It can be the endless interrupt itself: the program then waits on the busy processor (guess). Open a
  second SSH connection, `tools/cpu-time.sh` once more, then step 8, or the plug when that does not
  answer either.

### 8. An ordinary restart into stock

- [ ] `reboot` over SSH (with the release: `boot-guard stock`, a `reboot` would start DTTOS again),
      nothing else before it, and the time. `rmmod` is not needed.
- [ ] **To be seen:** the link goes away within some seconds and not only after 30 or 45: that would
      be the watchdog. Stock answers after about 95 s, as after every other restart.
- [ ] Stock is without WiFi, because `extra` is set. `/sys/fs/pstore/console-ramoops-0` into a file,
      before any other restart.
- [ ] The checksums of the protected volumes are those of the backup.
- [ ] **WiFi in stock again:** `tools/stock-wifi.sh`. After a crash made on purpose it says that the
      chip may be dead, and asks for the plug. So: the plug for half a minute, then
      `tools/stock-wifi.sh on`. The phone joins. `dmesg | grep pbus`: nothing.
- **Not to be found out here:** whether a warm restart alone brings a crashed chip back. For that stock
  would have to load its WiFi driver on a chip that may be dead. So `/etc/mt41p-wed-restart` stays
  off.
- **Pull the plug** when stock does not answer after five minutes, for half a minute, with `extra` as it
  is.

### 9. The bus timeout after a warm restart

Only reading, five minutes, any day: a normal `tools/try-image.sh` from a running stock **with its
WiFi driver**, `modprobe airoha-wed`, `dmesg | grep 'bus timeout'`, `boot-guard stock`. **Compare with
the value of step 3.** When they differ, stock's setting outlives a warm restart, and both
freezes happened with it on. Which part of stock writes the register was not looked up, and with
`extra` some of its modules are missing. So take it from a stock with its WiFi.

### Not in this trial: the full reset with the WED

Only to find the cause one day, and only when all of the above has passed. On another day, because
it may end with a power cut. What is needed then:

- First `rmmod mt7915e` and `modprobe mt7915e`, idle and without a `7`: three times with
  `wed_enable` off, then three times with it on. If that freezes the router, the fault is in
  stopping the WED, and not in the reset in place.
- Then once: the sentence into `$D/wed_reset_trial`, and `7`. Without traffic, without entries, the
  hand at the plug. **Nobody runs `iw`, `ethtool`, `txinfo` or the web interface during it.** If
  it dies all the same after 55 to 61 s, guess 2 is out.
- In the live log the twelve lines of the table in "Full reset", and whether `Message ... timeout`
  comes 5 s after the firmware load began. That settles guess 1.
- One round only. When it fails there is `WiFi is off until the router is restarted: a full reset
  failed` or `no answer to a command`, and the cables go on. Then step 8.
- After a freeze: as under "Always stop", and `/sys/fs/pstore/dmesg-ramoops-*` in stock too. Its last
  line is the last mark, `WED trial: chip reset` or `WED trial: firmware load`. That such a mark
  outlives a power cut has been seen once, with an older record.

### What one phone cannot show

Do not mark these as passed after a trial with one phone:

- **0025.** It needs a full reset with a client on each band, one more that leaves in the same
  second, and a `ping` between two clients (its first packet needs the key for broadcasts).
- **That a number never goes to somebody else.** A stream to client A, A leaves, client B
  joins: another number, and a capture on B shows no packet for A.
- **That nothing goes out without encryption.** A third device records the channel (monitor
  mode), a UDP stream runs to A, and WiFi on A goes off and on ten times, as fast as it goes.
  This filter for Wireshark must show nothing for A:
  `wlan.fc.type == 2 && wlan.fc.protected == 0 && !eapol && !(wlan.fc.subtype & 4)`
- **The waiting time with several clients.** Then the firmware may drop packets early (RED). One
  slow client may make the others wait, since nothing limits what waits for it in the chip (guess).
- **The brake that is missing** (see Risks): one client far away or asleep downloads as fast as
  the server sends, and wired NAT runs beside it on another cable. `ip -s link` and
  `ethtool -S lan1` before and after.
- Both bands at once: the WED has a ring for each.
- WPA3 and an open network, unless the phone joins those as well.

With one phone, but not tried yet: IPv6, 2.4 GHz, from one band or network to the other during
a download, `wifi down` and `wifi up` during a download with flows.
