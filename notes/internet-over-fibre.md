# Internet over the fibre: what is needed, in order

Written 2026-12-28, checked and corrected 2026-12-29. A study and a plan. **Of
the steps here only a part of step 2 has run on the router: the receiver, without a fibre.
Nothing here sends.** How far the receiving side is:
`fibre.md`. "The owner" is whoever the router and the line belong to.

What the words mean:

- **Confirmed** always has its evidence next to it. "Stock's code" means that
  stock's own module ran in an emulator on the PC (`tests/onu-stock.py`) or was
  read. That shows what stock writes. It does not show how the chip reacts.
- **Guess**: likely, not proven.
- "The sisters" are the RH821GWV-DG and the Nokia G-2425G, both EN7528. Both are
  online over fibre with the parent's code. The RH821GWV-DG has the same optics
  chip as this router, and its laser also hangs on GPIO 16.

## In short

- The parent already has all the parts: the GPON MAC driver, the optics driver
  with its sending half, OMCI and the web page. They are written for the EN7528.
- The GPON MAC of the EN7523 is nearly the same. The differences are listed
  below. They are values and a few registers, not another design.
- The kernel's Ethernet driver has the fibre port's queues but no way to use
  them. This is the largest piece of code that is missing.
- The laser calibration of this unit is there, in the format that the parent's
  driver takes.
- **What stands in the way is not code but the pin.** Without the pin group "pon"
  most likely no burst reaches the laser. With it, nobody has shown that GPIO 16
  still holds the laser off. This has to be measured first.
- **Stock itself lets the pin go for 1 to 2 ms at every start** (step 3). So the fibre
  is out when stock starts.
- The receiver has to work before anything else. Since 2026-12-29 it runs on the
  router without a freeze, for 24 minutes and without a fibre. It has not received
  anything yet (`fibre.md`).

## The steps in order

No step starts before the one above it has passed. "Dark" means without a fibre,
caps on, after a power cut.

| Step | What | Light possible? | Who decides |
|---|---|---|---|
| 1 | Whose line, and may we | no | owner |
| 2 | The receiver runs in the dark, then hears the exchange | no, the laser is held off twice | owner says when a fibre goes in |
| 3 | The pin: does GPIO 16 hold with the group "pon" on | with ours only if the guess is wrong. With stock yes: in its dip, and when it registers. Fibre out, except in A2 | owner, with a multimeter, a light meter and best an oscilloscope |
| 4 | Ethernet driver: the fibre's port and queues | no | nobody, up to the test on the router |
| 5 | MAC driver for the EN7523, listening only | no | nobody, up to the test on the router |
| 6 | The unit's own identity | no | owner |
| 7 | OMCI answers like stock | no | nobody, up to the first contact |
| 8 | The laser's pin is let go, no exchange | **possible.** It should stay dark | owner, with a light meter |
| 9 | Register with the exchange | **yes** | owner, once per try |
| 10 | Internet: VLAN and login | yes | owner |
| 11 | Every day: start by itself, lamp, web page, hardware NAT, phone | yes | owner |

Up to step 7 no package with a transmitter goes into an image, and the laser's
part is not even built.

### 1. Whose line is it

- **Known.** This is a shared medium: one fibre from the exchange feeds many
  homes. Light at the wrong moment disturbs the neighbours.
- **Before anybody sends on a line:** the contract, the provider's terms and the
  ownership of the router have to allow it. The holder of the contract agrees, the terms
  allow another device or other firmware, and the router is not on loan.
- **First of all stock has to get its internet over that line** with this router. Else
  nobody can tell later what does not work.
- **What changes:** if the provider manages the router from far (TR-069), that ends or
  changes, and so does the provider's help.
- **Fixed rules:** only the identity of this very unit, never another one's, never
  two devices with the same identity at the same time.
- **Another way:** an exchange of our own on the bench (a GPON OLT module), or a
  second line. Then no neighbour can be disturbed. Costs money, not looked up.
- **What could go wrong.** The provider sees a unit that behaves oddly and blocks
  it. Then stock on this router has no internet either until they undo it.

### 2. The receiver

- **Known** (`fibre.md`, on the router, without a fibre). The optics chip and the PHY's
  receiver run in the dark. The first driver froze the router in the step `phy` after
  4 minutes (2026-12-28). The changed one passed `phy` 1, 3 and 10, and then 66 and
  646 resets of the receiver, without a freeze (2026-12-29).
- **Not known.** `phy 60`, `pulse 60`, `mac` and `pulse-mac` have not run. A reset with
  light was never tried. That a read during a reset caused the freeze is likely, not
  proven.
- **Guess.** The PHY says "there is a signal" without one, because the optics
  chip's wire goes through the pin group "pon", which is off. If so, step 3 also
  decides whether the receiver can work well.
- **What could go wrong.** A read of a dead register stops the bus, and the
  watchdog restarts the router into stock.
- **Passed when:** `phy`, `mac` and the resets run for an hour in the dark; then, with the
  fibre in, a light level near what stock shows, a stable sync, state O2, and the
  exchange's messages can be read. All counters of sent bursts stay 0.
- **What it gives us:** the exchange's `Upstream_Overhead` and its ranging
  messages. With them the numbers in step 9 can be worked out before we send.

### 3. The pin and the pin group "pon"

What is confirmed:

- 0x1fa20218 bit 0 switches the group on. Linux's list for it is the pads 28 to 33,
  GPIO 16 to 21 (`pinctrl-en7523.c`). Stock's kernel lists 28, 29, 30, 32 and 33,
  without 31 (GPIO 19). Pad 28 is in both: GPIO 16, the laser's pin.
- Stock sets that bit in three places (stock's code: the GPON mode, the PHY's start and
  the PHY's reset). It still drives GPIO 16 as a normal GPIO: high, and low at two
  moments. One is the exchange's `Upstream_Overhead`. The other is the dip below.
- 0x1fa20224 bit 16 is "force GPIO" for this pin. **We found nothing in stock that sets
  it.** Its modules do not write this register. Its kernel has a function for it
  (`SET_GPIO2_EN`), and no file of the root file system has that name in it. Its pin
  driver would set the bit when a GPIO is asked for through it, but stock's device tree
  has no `gpio-ranges`, so nothing gets there. A1 will show it.
- **Our kernel defines that register and never uses it.** Its pin driver even
  writes 0 to both registers when it starts. It does not start here, as our device
  tree has no node for it. It must stay so until this step is through.
- Another public tree for this chip family,
  [`Sirherobrine23/airoha_kernel`](https://github.com/Sirherobrine23/airoha_kernel) (commit
  83fc64e197ba, `drivers/pinctrl/airoha/pinctrl-airoha.c`, GPL-2.0-only), sets the force bit
  when a GPIO is requested, and takes it away when it is given back. So a crash or an unload
  would give the pin away. In ours the bit would be set once and stay.
- On the router both registers read 0 with our firmware (2026-12-27).
- **The sisters prove nothing here.** On the EN7528 the group holds GPIO 17 to 20
  and not 16.

**The dip: stock lets the pin go for 1 to 2 ms at its start.** Confirmed 2026-12-29 in
stock's own log of three starts, all without light coming in. After the line
"Connection Start", in seconds since its kernel started:

| Start | Pin low from | High again | Low for |
|---|---|---|---|
| 2026-12-26, the first look at stock | 42.3176 s | 42.3191 s | 1.5 ms |
| 2026-12-27, after a try of our image | 50.1151 s | 50.1162 s | 1.1 ms |
| 2026-12-28, after another one | 46.1487 s | 46.1507 s | 2.0 ms |

- **Where it comes from** (stock's code, first part of `tests/onu-stock.trace`).
  `xmcs_set_connection_start()` calls `phy_mode_config_for_mac()`. That one sets the pin
  high, resets the PHY (5 ms), switches the group on and puts the pin back to what it was
  meant to be before: low, since the calibration at the start. Then
  `xmcs_set_connection_start()` lets the pin go itself, low once more. High comes from a
  thread that resets the MAC afterwards. In the emulator that thread does not start by
  itself, so the test calls its function. The order is the one in the logs.
- **The group is on during the dip, and the optics chip has its laser settings by then.**
  Whether light comes out is not known. Nobody measured it.
- It does not wait for light or for the exchange. The longest log (84 minutes) has one
  dip, and one "Connection Start". That each further "Connection Start" brings another
  one follows from the code. It was not seen.
- **So every start of stock with a fibre in is a risk for the line.** We have three logs,
  and the dip is in all three. The rule in `fibre.md` covers it: the fibre is out before
  every start of stock.

What is a guess:

- That GPIO 16 wins even with the group on. Stock's behaviour speaks for it.
- That the force bit makes this certain. Its name says so. Nobody has tried it.
- That the group carries the wires "send now" (burst enable) and "light is there"
  from and to the optics chip. The parent's driver for the EN7528 has names for the four
  wires of that chip's group: TX_FAULT, TX_SD, RX_SD and BURST_EN. It says that the ONU
  needs the group (`phy-xpon-core-onu.c`). If it is the same here, the group is a second
  lock today, and sending is impossible without switching it on.

**The measurement, without a fibre except in A2.** It must show the pad, not a register: the
GPIO's data register can say "high" while the pad belongs to someone else.

First with stock, where nothing of ours can go wrong:

| | What | Expected | What it says |
|---|---|---|---|
| A1 | Stock up, fibre out, caps on. Read 0x1fa20218, 0x1fa20224, 0x1fbf0204. Multimeter from the laser's pin to ground | bit 0 set, force bit 0, bit 16 set, 3.3 V | the group is on and the pad is high |
| A1b | Stock starts, fibre out, caps on. Oscilloscope or logic analyser on the pin. A multimeter is too slow for this | 3.3 V, then 0 V for 1 to 2 ms, then 3.3 V. Within the first minute | the pad follows the GPIO low **and** high with the group on. Needs no fibre and no working line |
| A2 | Stock registers, fibre in, its normal use. Needs a line on which stock works. When the fibre goes in: below | the pad falls to 0 V when its log says `ledTurnOff(LED_PHY_TX_POWER_DISABLE)` | the pad follows the GPIO low with the group on. A multimeter is enough |

**A2: when the fibre goes in.** Stock starts with the fibre out. The dip has to be over:
after "Connection Start" its log has `LED_PHY_TX_POWER_DISABLE` with On, Off, Off, On ("On"
is the pin high, the laser held off). Without the log: wait 2 minutes. Only then the fibre
goes in. It comes out again before anything restarts the router. If stock restarts by
itself meanwhile, the dip comes with the fibre in. We cannot prevent that.

Registers under stock: it has no `devmem`, but its program `sys` (a link to `tcci`) reads
them. The answer comes in the kernel's log. This is read from its code and from one of its
scripts, and was not tried:

    sys memrl 1fa20218
    sys memrl 1fa20224
    sys memrl 1fbf0204

**`memrl` reads. `memwl` writes, and it is one letter away.** A slip at 1fbf0204 could let
the laser's pin go. So these lines are pasted and never typed, with the fibre out.

Where to touch the pin on the board is not known: a photo of the board is needed.
**A probe that slips and joins the pin to ground lets the laser go.** So the meter is
fixed to the pin while the power is off, and nobody holds it by hand.

Then with ours, fibre out, after a power cut, so that the optics chip has no laser
settings. The caps are on in B1 and B2. Before the write in B3 the light meter goes into
the router's socket instead of its cap, and stays there until B4 is done (B5 the same):

| | What | Stop when |
|---|---|---|
| B1 | GPIO 16 is an output and high. Pad 3.3 V | not 3.3 V |
| B2 | Set 0x1fa20224 bit 16, read it back | it does not stay set |
| B3 | Set 0x1fa20218 bit 0, read it back. Watch the pad for 10 minutes, light meter (1310 nm) at the router's socket | the pad moves at all, or more than -40 dBm |
| B4 | Group off, then force bit off. In this order | |
| B5 | Not needed for step 8, and only if A1b or A2 passed: B3 once more **without** the force bit. It says what happens when the bit gets lost | the pad moves |

- **What A1b, A2 and B3 say together:** most likely the pin is ours with the group on.
- **None of them proves it.** Stock changes something in the fibre block close to each
  edge that we would see. In A2 it writes the front of the burst and sends the MAC to O3
  right after the pin goes low (`tests/onu-stock.trace`: PHY 0x400 to 0x408, MAC 0x0bc
  = 3). In A1b the PHY's reset ends just before the pad falls, and the MAC's reset begins
  when it rises. In B3 the fibre block is at rest and could hold the pad high by itself.
- **The proof is the first thing in step 8:** the pin goes low and high by our hand, and
  nothing else changes. Without A1b or A2 step 8 does not begin.
- **When the pad moves:** the pin is no lock. Then there is no sending with this
  plan. Another lock would be needed first, for example the optics chip without any
  laser setting, or a wire on the board.
- **The owner decides:** opening the case, the meters, and one write to each of the
  two registers. The tool for B2 to B4 is not written. Today every script of ours
  refuses to go on when the group is on, and that is right.

### 4. The Ethernet driver (`airoha_eth.c`)

The fibre port is GDM2, its queues are QDMA1. What is there, what is not (our kernel
6.18.71 with our patches, read 2026-12-28; stock's side from `tests/onu-stock.py`):

| | State |
|---|---|
| QDMA1: rings, interrupts, both directions running | there |
| Receive ring 15 for OMCI, with its interrupt | there |
| GDM2 as port, always led to QDMA1 | there |
| Fields for the GEM port, the channel and the OMCI bit in the message words | defined, not used |
| A `gdm2` node in the device tree | missing |
| Opening a sending channel (0x1fb51524) for each T-CONT | missing. Only the code for the loopback inside the chip opens them, all at once |
| Receive channels 0x1fb51528 = 3 | missing outside the loopback |
| Closing and emptying a channel's queues (QDMA 0x0a0) when a T-CONT goes | missing. The register is there, but the driver only ever opens queues |
| Buffer limit per channel (QDMA 0x1028 bit 29 and 0x10d0) | missing. Our driver clears bit 29, 0x10d0 has no name |
| Channels of the hardware path (0x1fb5140c) | missing |
| **Sending: the GEM port in word 0** | **wrong for the fibre.** On this chip our driver always writes a special tag into those bits |
| **Receiving: OMCI bit and GEM port** | not looked at. A frame that names no source port is thrown away, and OMCI frames likely name none |
| A door for the MAC driver | missing |

Stock's words for a frame to the fibre (confirmed, stock's code):

- word 0: bits 29:14 GEM port, bit 8 OMCI, bits 7:3 channel, bits 2:0 queue
- word 1: bits 23:20 port, 2 for the fibre; bits 19:15 channel again; bit 31
  "never drop" for OMCI; bits 30:24 = 0x7f no meter; bits 10:6 = 0x1f and 5:0 = 0x3f
  no counters

A received frame: word 0 bit 8 OMCI, bit 11 CRC error, bits 29:14 GEM port (stock's code),
bits 7:3 channel (guess, from the header `airoha_regs.h` in `Sirherobrine23/airoha_kernel`,
commit 83fc64e197ba).

**Different from the EN7528's driver (`econet-eth`):** other places of all these
bits; other addresses (there 0x1fb55004 and 0x1fb55090); the limits per channel are
32 with a total of 47 per channel in use, about a second after the service is up.

**The way to do it.** The parent's MAC driver makes `pon0` itself and asks the
Ethernet driver for five functions (`en75_pon_attach`, `_detach`, `_xmit`,
`_flow_set`, `_flow_flush`). The same five in `airoha_eth.c` keep one MAC driver for
all routers. What a received frame says (GEM port, channel, OMCI, CRC) should come
over in one common form, as the bits differ per chip.

- **What could go wrong.** It touches the path of every frame of the LAN and WiFi.
  A mistake there takes down the whole router. GDM2 can not be the fibre port and
  the chip's loopback at the same time.
- **Proven dark:** GDM2 has a loopback inside the chip. Our driver has code for it, for
  boards whose WAN is on another port. It has not run on this router. With it a frame
  sent on QDMA1 should come back without MAC, laser or fibre. That would check rings,
  words and channels. Whether the GEM port survives the way back is a guess.
- **The owner decides** about the trial start of that image.
- Hardware NAT over the fibre comes later (step 11).

### 5. The MAC driver for the EN7523

Nearly all registers that the parent's driver uses exist in stock's code for this chip,
at the same offsets. `tests/onu-stock.py` compares them. The exceptions (2026-12-29):

- **0x240 and 0x244.** The parent writes 0x240 and reads 0x244 before every O3, to
  measure the delay in the chip (`onu_set_internal_delay()`). Stock here only reads 0x240
  and never touches 0x244. **This must not come along:** a read of a dead register can
  stop the bus. It is not needed either, stock uses a fixed value (0x208 in the table).
- **0x3cc.** Stock only writes it. The parent reads it with its test parameter
  `mac_3cc`, and in its file `regs` for root (`onu_regs_list`). Leave both reads out.

In `gpon-onu-hw.c` the EN7528's values stand in the code. They have to become a table per
chip:

| What | Parent, EN7528 | EN7523 (stock's code) |
|---|---|---|
| Interrupt | none, looks every few ms | own line: MAC 42, PHY 43, "power is going" 34 |
| Choice of the mode, 0x1fb00070 | low 3 bits | low 8 bits, 0 = GPON |
| Reset before O1 | MAC 0x3a0 bit 0 | SCU 0x834 bit 31. Stock has a function for 0x3a0 too, but does not use it here |
| Pin group | 0x1fa200e4 bit 8, 0x1fa200ec bit 1, and a pin driver by name | 0x1fa20218 bit 0 only |
| 0x200 bit 26 | set | clear |
| Answer time 0x0ac | 0x58b at O1, 0x577 at O2 | 0x577 always |
| Delay in the chip, 0x208 | 0x001c1440 at O1, then a forced value from a measurement at O3 | bits 15:8 = 0x0d, nothing forced |
| 0x264, 0x268 | clears 0x264 bit 8, does not use 0x268 | 0x264[31:16] = 0x2710, 0x268 = 0xf8000002 |
| 0x0b8, the message with the serial number | set at O1 | not written on this way, only when a backup line comes back (type B) |
| T-CONT places | 0 to 15 | 0 to 15 the same, 16 to 31 through 0x180 and 0x184 |
| T-CONT place 0, for OMCI | the ONU-ID is written there. Without it the exchange threw the unit out | nothing is written, it stays 0x00ff. Stock's code takes the ONU-ID as place 0 by itself |
| First data T-CONT | place 1 | the same |
| Bits of the fine delay | PHYSET5 with a switch-on bit | PHY 0x433c bits 7:0, no such bit |
| After "ready" | nothing | lines up the sending clock, PHY 0x4110 and 0x4150, up to 7 tries |
| Written by stock here and never by the parent | | 0x084 (key switch, only bit 0), 0x180 (places 16 to 31), 0x21c (last message when the power goes), 0x268, 0x360 (drops repeated messages), 0x368, 0x37c, 0x380 (listening mode), 0x3a4, 0x3a8 (sleep) |

The guard bits are no difference: both take 20, whatever the exchange says.

Confirmed besides:

- The reset, the set-up and every message from O1 to O5 as a list of writes:
  `tests/onu-stock.trace`. 26 steps, 129 writes, the same from three start states.
- The first sending time (O4) is written in the same way: whole bytes to MAC 0x0a8, the
  last 3 bits to the PHY.
- The table of GEM ports, the encryption keys, the serial number and the messages to
  the exchange use the same registers in the same way.
- Linux already has both resets (PHY 0x830 bit 0, MAC 0x834 bit 31).

Guess: that the values above are also right for this exchange. The fixed fine delay
0x0d and the fixed 20 guard bits come from stock. If stock works on this line, they
are good enough.

- **What could go wrong.** A wrong sending time puts our burst on a neighbour's.
  The MAC does not answer before the mode and the reset are right, and the bus stops.
- **Proven dark, on the PC:** the built module runs in the same emulator and must
  give the list `tests/onu-stock.trace`, with these exceptions:
  - The first section is stock's dip. **Ours must not do it:** the pin stays high.
  - The four steps "Ranging_Time 0x1234c" are stock's arithmetic. The parent's default
    gives 0x12348 and 4 there, and that is no mistake. Nobody goes back to stock's way
    only to match the list.
  - Any other difference is made on purpose and has its reason next to it.
- **On the router:** without a fibre it must stay in O1, with the counters of bursts at 0.
- **Where:** in the parent, as a table per chip, on top of the receiving part for the
  EN7523, which is there already. The sisters must keep their exact writes. That needs a trace of their driver before
  and after.
- The package `g2425g-gpon-onu` always contains the laser's part and is for the
  EN7528 only today. Before it is built here at all, it needs a build without that
  part. **The transmitter does not come along in this step.**

**Open: a new sending time in O5.** When the exchange moves a unit that is already
registered, there are two ways to compute it, and **the parent's default is not stock's**:

| Way | Where | Example: 7 bits later, 0x12345 to 0x1234c |
|---|---|---|
| Stock's. Uses MAC 0x35c bits 1:0, which come from the hardware | this chip's stock. The parent with `o5_eqd_mode=0`, the same in 3000 random cases | 0x12338 and 4: moves by **-9 bits**. When 0x35c reads 3: 0x12378 and 4, **+55 bits** |
| A plain split, as in O4 | the parent's default since r17 (`onu_eqd_split()`) | 0x12348 and 4: **+7 bits** |

The moves are counted as "MAC's delay plus PHY's bits". That is how the parent counts too.

- **Known from a live line** (EN7528, parent `notes/research/gpon.md` 13.7). With stock's
  way a request for -6 bits moved the burst by +10, and the exchange asked again 3 seconds
  later. Counting this way foretold the exchange's next request to one bit in 13 of 16 cases:
  that speaks for the way of counting. With the plain split the unit stayed in O5 for 31
  seconds instead of 8 to 15 (medians). It still falls out. The one unit that works there has
  never got such a request in O5.
- **Not known: which way is right on the EN7523.** Its hardware may add something that
  this count does not have. So it is an open question for step 9.

**The PHY's sending half**, left out of the receiver on purpose (stock's code):

| Register | For |
|---|---|
| 0x400, 0x404, 0x408 | the front of a burst: guard, pattern, delimiter, length. Same layout as the EN7528 |
| 0x433c | fine delay, 0 to 7 bits |
| 0x4110, 0x4150 | lining up the sending clock |
| 0x424, 0x434, 0x438 | counters of sent frames and bursts |
| 0x4244 bits 29:28 | sends **without** being asked. Only for test patterns. Must never be written |
| 0x4a0, 0x4a4, 0x510, 0x520 | test patterns. The same |

**Stock does a "GPON Tx Calibration" at every start** (its log has the line). On that
way its code switches on a test pattern and forces the burst (0x4244) while it sets
up the optics chip. Whether light comes out then depends on GPIO 16. We do not copy
this. The parent's driver uses the unit's stored values instead, and this worked on
the RH821GWV-DG.

### 6. The unit's identity

- **Known.** The exchange knows the unit by its serial number. Stock takes it from
  U-Boot's environment. The parent's loader knows only the Nokia's place (a flash
  partition `ri`) or a value typed in by hand. So a reader for the environment is
  needed. It only reads.
- Stock can also use a registration number and a password. Whether a line needs
  one, its provider knows.
- **What could go wrong.** The serial in the log or in a bug report. The parent hides
  it in its messages already.
- **The owner decides** whether our firmware may use the identity.
- **Proven dark:** the reader's test runs with a made-up environment.

### 7. OMCI

OMCI is how the exchange asks the unit what it is and sets up its service. A unit
that answers unlike stock may get no service.

- **Known** (parent, `notes/research/omci.md`): the program is complete and has
  profiles for two models. What it must know about this unit: maker's code, equipment
  name, hardware and software versions, OMCI version, product code, the list of parts
  that stock shows, on which part the service hangs, and whether a phone port is
  announced.
- **Known here:** stock's program is of the same family as the RH821GWV-DG's, but
  another build. It gets the LAN port, the phone port and the versions from start
  scripts. The equipment name and version are in the environment or a default.
- **Guess:** that `rh821gwv` as a profile is close. It needs its own one.
- **How to get it without sending:** run stock's OMCI program on the PC and ask it for
  its list, or ask it on the running stock (reading only, with the owner's yes).
- **What could go wrong.** The exchange may offer new firmware over OMCI. Ours says yes
  and throws it away. It never writes flash. This has to stay.
- **Proven dark:** the parent's replay test with a list made from stock's answers.

### 8. The laser on the bench

Only after B3 and one of A1b or A2, with a light meter for 1310 nm in the router's socket
instead of the cap, and no exchange on the other end. **This is the first step in which
our firmware lets the pin go. It is not worked out here, and no code for it was written.**

The calibration (checked 2026-12-28 with the parent's own code on the backup; only
yes or no was printed, no value):

| Question | Answer |
|---|---|
| Is it there, where | yes: UBI volume `art`, offset 0x60000, 0xa0 bytes |
| Does the parent's code read this format | yes: little-endian words, its mark is accepted |
| Current, power and both words for the burst's timing | set |
| Below the driver's limits | yes |
| Wanted sending power | set, and in the range that the driver allows (0 to 5.4 dBm) |
| Which control loops | both, the mode that the driver knows |
| Would the driver's `en7571_tx_program()` take it | yes, by its conditions, copied into a small program. The function itself did not run |
| Words for the photodiode's bias | not set, stock and ours use defaults |

- **Known from the sister:** the chip keeps an old fault in 0x101 bit 7 until it is
  cleared after the pin goes low. The current has to follow the temperature.
- **Guess:** that this unit's values give the right power with our driver.
- **What could go wrong.** Steady light, too much light, light after a crash.
- **Order:**
  1. **Is the pin a lock?** After a power cut, so the optics chip has no laser settings.
     Force bit on, group on, a meter on the pad. GPIO 16 low: the pad must fall to 0 V.
     GPIO 16 high: it must come back to 3.3 V. Several times, some seconds each. Nothing
     else changes meanwhile, and it stays dark. If the pad does not follow both ways, or
     there is light, the pin is no lock: stop, and step 8 ends here.
  2. Pin high, chip programmed: dark.
  3. Pin low, nothing asks to send: still dark. Only this one shows that the burst wire
     is right.
  4. A crash and a power cut in that state: dark again.
- **What it can not show:** the power of a burst. The MAC only sends when an exchange
  asks for it. Stock's test pattern would give steady light. We advise against it: the
  first light should be the first answer in step 9, or on an exchange of our own.
- **The owner decides** yes or no, and should have the meter. Without one, this step
  has no proof.

### 9. Registering

- **Known from the sister on a live line:** the order O1 to O5; a long preamble at
  O3; after the first contact the exchange throws the unit out once and expects it
  back within about 2 seconds; stock lets the laser go at `Upstream_Overhead`. This
  chip's stock too, and besides for 1 to 2 ms at its start (step 3).
- **Guess:** that this exchange behaves the same.
- **What could go wrong.** Bursts at the wrong time disturb the neighbours. The driver
  has its brakes: a limit on the time, a halt after light without a burst, a fault or
  too many tries. They have been tried on the EN7528 only.
- **First:** compare on paper. The messages heard in step 2 go through stock's code
  and through ours in the emulator. Both must give the same registers, except where step 5
  says why not. A new sending time in O5 is one of these places.
- **Open:** which way is right for a new sending time in O5 (step 5). The parent's driver
  writes each such request and what it did into the log ("O5 EqD"). The exchange's next
  request then shows whether the burst moved as asked. Before the first try somebody has
  to decide, with that table, which way it starts with.
- **The owner decides** each try: stands by, pulls the plug, and has stock in bank 2 as
  the way back.
- **Passed when** O5 holds for an hour and no counter of errors runs.

### 10. Internet

What providers ask for in general. Which of it a line needs is in the contract and in the
settings of its own router:

- GPON, with the router itself as the end point, or as a bridge.
- Internet: PPPoE with a login or DHCP, often on a VLAN of its own, IPv4 and IPv6.
- Remote management by the provider. Stock has programs for TR-069 and for USP.
- Phone: SIP, sometimes on a second VLAN with its own address and routes.

For us: `pon0.<vlan>` as `wan`, with PPPoE or DHCP, set in the web page. The numbers and the
login come from the owner or from stock's settings, not from git.

- **Guess:** that VLAN and login are all that a line asks for. A provider can also look
  at the MAC address or the service's name in PPPoE.
- **What could go wrong.** Login refused, or accepted from one MAC only.
- **The owner decides:** TR-069 yes or no. We suggest no. And whether the phone line
  must go on working. If yes, stock stays the daily firmware until ours has it.
- **Before the fibre:** PPPoE on a VLAN can be tried on a LAN port against a test
  server.

### 11. Every day

Not looked at closely: start by itself, the lamp, the web page (exists in the parent),
hardware NAT over the fibre (parent patches 0049 and 0051 are for the EN7528), the
phone, and what happens to the laser during a restart, an update and a crash. The last
one belongs to step 8.

## What can be done now without ever sending

| What | State |
|---|---|
| Stock's registration as a list, the message words, stock's arithmetic for the sending time, the comparison of the registers | **done 2026-12-29**: `tests/onu-stock.py`, `tests/onu-stock.trace`. Runs only where the backup is |
| Calibration: does the format fit | **done** once by hand, yes or no only. No test in git, as it reads this unit's data |
| Table per chip in the parent's MAC driver, listening only, checked against that list | not begun. Next in line |
| Reader for the identity in U-Boot's environment, with a made-up one | not begun |
| OMCI profile from stock's own program | not begun |
| Ethernet driver: the five functions, first the receiving half | not begun, see below |
| Measurements A1, A1b and A2 with stock | needs the owner and the pin's place on the board. A1b needs an oscilloscope or a logic analyser, A2 a line on which stock works. The commands for the registers are known from stock's files, not tried |
| The tool for B1 to B4 | not written. Needs the owner's yes to the measurement first |

**Why the Ethernet part was not written now:** it sits in the path of every frame,
nothing in the image would use it, and on the PC it can only be compiled. It should come together with the loopback test on the
router. No `pon0` exists.

## The largest unknowns

1. **Who holds the laser's pin with the group "pon" on.** Every step that sends
   hangs on it.
2. **Whether the receiver hears anything**, and whether it can with the group off. Since
   2026-12-29 it runs in the dark without a freeze. Light was never in the fibre, and a
   reset with light was never tried.
3. No light was ever measured on this router, neither received nor sent. "High is off"
   comes from stock's code and the sister.
4. Whether our list of writes makes this chip work. Emulated hardware says yes to
   everything.
5. Whether the frame words work as stock's code says. OMCI frames without a source port
   are the likeliest trouble.
6. Whether the brakes work on this chip: the counters of sent bursts have never been
   seen to count here, and only sending can show it.
7. What the laser does in a crash, a warm restart, in the first moments after power on,
   and in the 1 to 2 ms at stock's start in which the pin is low. The pin before U-Boot
   was not measured.
8. How this exchange treats a unit that does not answer exactly like stock.
9. Whether a line needs a registration number or a password besides the serial.
10. What the T-CONT's removal looks like in stock. The order depends on answers of the
    hardware, so the test leaves it out.
11. Which arithmetic moves the burst to the right place in O5 (step 5).

## Evidence

- Stock's modules `xpon.ko`, `phy.ko`, `fe_core.ko`, `qdma_wan.ko` and the start
  scripts, from the backup of 2026-12-26. Facts only, no code taken. Its kernel and
  device tree for the force register and the group's pads.
- Stock's kernel log of three starts (2026-12-26, 27 and 28), in the backup.
- Parent: `packages/g2425g-gpon-onu`, `packages/g2425g-optics-en7571`,
  `packages/g2425g-omci`, `notes/research/gpon.md`, `omci.md`, `en7570.md`.
- Kernel 6.18.71 as built for this router: `airoha_eth.c`, `airoha_regs.h`,
  `pinctrl-en7523.c`.
- For comparison `Sirherobrine23/airoha_kernel`, a public tree with a draft for this chip
  (GPL-2.0-only, commit 83fc64e197ba). For this study it was read, and nothing was taken.
  Three patches for the Ethernet driver do come from it, with their authorship (`plan.md`).
