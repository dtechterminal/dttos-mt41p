# Fibre: receive only

**This gives no internet access.** It is the first stage: the router listens to the fibre and
never sends. Nothing was received yet.

State on 2026-12-29: on 2026-12-28 the router froze in the step `phy`. The drivers and the
script were changed for that. On 2026-12-29 the changed ones ran on the router, without a
fibre: the receiver was on for 24 minutes, without a freeze ("On the router"). The steps
`phy 60`, `pulse 60`, `mac` and `pulse-mac` have not begun. No fibre was ever in the socket
with our drivers. How it goes on: "The next try", then "Resets in the dark".

All of this is for developers, with somebody at the power plug. "The owner" is whoever the
router and the line belong to.

"Confirmed" below says where it was seen. "Guess" and "likely" were not.

## The rule

The laser must not transmit. The first point is what holds it off. The others
make a mistake less likely, and stop the test when something is wrong:

1. **GPIO 16 is high.** Our boot guard drives it before Linux starts, then the
   device tree's hog keeps it (seen on the router 2026-12-26, `board-facts.md`).
   No driver here touches it.
2. **No code for sending.** The modules are built without the file that has it
   (`en7571-tx.c`). A test looks for it in the built modules.
3. **The optics chip has no laser settings** after the power was cut. That is
   why pulling the plug is part of the plan. The script goes on only when
   `/sys/fs/pstore` is empty and its driver `ramoops` is there: RAM keeps the
   log of the kernel before over a restart, not over a power cut (seen on the
   router, `board-facts.md`). A short one can leave it, and then the script
   refuses. `device/check-image.sh` wants the driver and its
   place in RAM.
4. **The monitor and the script stop** when the pin, the pin's group, the PWM,
   the optics chip or one counter of sent bursts is not as it should be. They
   cannot make the pin high again: then only pulling the plug helps.
5. **The fibre is out, with the caps on, before every start of the stock
   firmware.** Stock can switch the laser on, and lets its pin go for 1 to 2 ms at
   every start (step 3 of `internet-over-fibre.md`). With an image that cannot write the
   boot flags every next start is stock: after `boot-guard stock`, after a power cut,
   after a restart from the web page or by a short press on the reset button, and after a
   crash. With one that can, as the installed one since 2026-12-29 (`boot-guard state`
   says `flags=rw`), the next start is DTTOS again once it was found good, but stock when
   that start fails, after three crashes, and after `boot-guard stock`. So nobody can
   count on it: **the fibre is out before any restart, with any image.** **A crash gives
   no time**: our kernel restarts by itself after one to three seconds
   (`CONFIG_PANIC_ON_OOPS`; `CONFIG_PANIC_TIMEOUT=1`, later in the start `kernel.panic=3`),
   and stock is up in about 80 seconds. A program cannot see whether the fibre is in the
   socket, so the long word stays as well.

No light was ever measured on this router. That GPIO 16 high means "laser off"
comes from the stock modules only.

## What is there

| Part | What it does | Where |
|---|---|---|
| `i2c-en7528-sif` | the bus to the optics chip | parent, unchanged |
| `optical_frontend` | the frame for optics drivers | parent, unchanged |
| `en7571` | the optics chip, receiving half | parent, unchanged |
| `phy-airoha-xpon`, `phy-airoha-xpon-en7523` | the chip's PON PHY. Only they touch its registers, one access at a time | parent, the second is new |
| `gpon-rxmon` | listens to the GPON MAC, never past state O2. Asks for a new reset of the receiver when there is light and the PHY does not lock | parent, learned about this board |
| device tree nodes, all switched off | patch 0020 | `device/openwrt-patches/` |
| `mt41p-fibre` | shows the pin's registers, switches the nodes on | `tools/fibre-rx/` |
| `fibre-rx.sh` | loads one module at a time and checks | `tools/` |

The modules are in no image and nothing loads them by itself. They are built
with `tools/fibre-rx/build.sh` and copied to `/tmp` on the router.

The nodes are in the image. They are `disabled`: Linux makes no device from
them. `device/check-image.sh` accepts exactly these four nodes and the optics
chip's below the bus, only switched off, and only without a pin. It refuses any
other node with an address of the PHY (0x1faf....), the MACs (0x1fb6....) or the
bus (0x1fbf8...), or with a word like "pon", "laser" or "bosa" in it.

## On the router

2026-12-28, without a fibre, after a power cut, own image, modules built for its kernel.
Router and laser pin were looked at every 10 seconds, GPIO 16 was high every time.

| Step | What was seen |
|---|---|
| `optics 1` | passed. EN7571 revision 7 at the bus with our clock setting, calibration found, laser values 0 |
| `ddm 1` | passed. 50 degrees, 3.29 V |
| `apd 10` | passed. Bias 37.0 V, no light in 61 looks |
| `phy 10` | first try: stopped by a check that was wrong (0x424). Second try: ran for 4 minutes, then **the router froze** and the watchdog restarted it into stock. No message in the log of the crash |
| `mac 10` | not begun |

2026-12-29, 01:21 to 02:02, again without a fibre and after a power cut, with the changed
driver (parent commit 80d3f52, modules built for the kernel of an image that wrote nothing
to the flash). GPIO 16 was high in all 248 looks, no light, no message of the kernel about a
hang or an error:

| Step | What was seen |
|---|---|
| `optics 1`, `ddm 1`, `apd 10` | passed. 50.7 degrees, 3.29 V, bias 37.1 V. The light power reads 0 to 51 nW, and the chip says "no light" |
| `phy 1`, `phy 3`, `phy 10` | passed. No resets in the dark. The first driver froze the router after 4 minutes here |
| `pulse 1` | passed. 66 resets of the receiver, 25496 reads meanwhile |
| `pulse 10` | passed. 646 resets, 255145 reads. The first driver froze after about 47 |
| `phy 60`, `pulse 60`, `mac`, `pulse-mac` | not begun |

So the freeze is gone with the changed driver, in 24 minutes with the receiver on. That a
read during a reset was the cause is now more likely, still not proven: nobody saw such a
read on the router. A reset with light in the fibre is still untried.

The image for this test has to be one that knows the volume for the settings. An older
one was started by mistake at 00:35: it could not mount that volume, its root stayed
read-only, the network never came up, and it went back to stock by itself after 10
minutes. Nothing was changed on the flash.

## The freeze in the step `phy`

What was seen (router, 2026-12-28):

- The PHY said LOS 0 all the time, that is "there is a signal", without a fibre. The
  optics chip said "no light" at the same time. So the PHY's LOS says nothing here,
  likely because the wire goes through the pin group "pon", which is off.
- The router stood still after 4 minutes. There was no message and no "Oops".

What the code says (read on the PC, 2026-12-28):

- **Our driver** took LOS 0 as a reason to reset the receiver again, every 5 seconds:
  bits 31 and 27 of 0x1faf0108 on for 1 ms. In those 4 minutes that was some 50 times,
  all without light. Nothing kept the other core away meanwhile. There the monitor
  read the PHY about 30 times a second, and `mt41p-fibre` read it round the driver.
- **Stock's `phy.ko`** does the same reset, but only when its LOS says "signal", and
  with the pin group on. It holds a lock with interrupts off over all of it
  (0x1e56c to 0x1e5f4). Its counters are read under the same lock.
- **Stock's kernel** switches a timeout on for this bus (0xc0117e5c): a read that
  nothing answers ends after about a second. Ours has none.

**Likely cause, not proven:** a read met such a reset, nothing answered it, and without
the timeout the bus stood still. Nothing on the PC can show that the real PHY does this.

What was changed, so that it cannot happen in any of these ways:

- Every access to the PHY takes one lock, and the reset holds it until 10 us after its
  end. While the PHY is in reset for good, before and after its use, nothing is touched.
- **Without light the PHY is never reset**, except in the two steps made for that, see
  "Resets in the dark". The optics chip says whether there is light, not the PHY. The
  PHY's receive counters are left alone, too. What stays: its state and its LOS are read,
  and the counters of what is sent. Those guard the laser. Before each reading of them the
  driver writes one command (bit 3 of 0x424), as before and as stock does. So in the dark
  that is otherwise the only thing written to the PHY.
- **When a fibre goes in later**, the monitor sees the light within a second. The PHY
  then has 5 seconds to lock by itself. If it does not, it gets one reset every 5
  seconds, as in stock, until it is ready. The monitor leaves the MAC alone meanwhile.
- `mt41p-fibre` has no PHY registers any more. The script reads them through the
  driver, in `/sys/kernel/debug/en7523-xpon-phy`.
- The script writes a line into the kernel's log before each look and each change.
  That log survives a freeze, see "The next try".

**The bus timeout** is a separate thing, and in no image so far: the patch lies in
`device/openwrt-patches/trial/`, which the build leaves out. For a trial image copy it one
folder up. It switches on what stock's kernel has: such an access ends after about a second
and the kernel's log names the address ("no answer from the peripheral bus at ..."). The
script stops then. It is not needed for the changes above.

- Confirmed in stock's code: the registers (0x1fb00060, 0x58, 0x3c), the values and
  their order. The number of the interrupt (47) is in stock's device tree.
- **What it could make worse:** when a chip is dead, for example the WiFi chip, our
  kernel freezes today and the watchdog restarts the router after half a minute. With
  the timeout every access takes a second and the router may crawl on instead. Stock
  did that for 12 minutes on 2026-12-27 (`way-back.md`). So it goes into a trial image
  first, not into the image for every day.
- Tried in an emulator with a changed kernel: the clock driver starts with it, and an
  interrupt made up there gives the message.
- Guess: that the PHY hangs on this bus, and that the timeout ends the freeze. Stock has
  a second timeout for another bus (0x1fa000d0). That one is not switched on.
- **With such an image, only modules from the parent's `g2425g-gpon` 0.1-r13 or later.**
  Older ones would write the 0xdeadbeef back into the PHY.

## Confirmed

- **The chips.** The optics chip is an EN7571 at address 0x70 of the bus at
  0x1fbf8000, with register numbers of two bytes (stock `phy.ko` and `sif.ko`).
- **The PHY's registers.** Stock's code uses 107 offsets at 0x1faf0000. Two ways
  of looking gave the same list. Our driver uses only offsets from it.
- **The set-up for GPON.** Stock's `phy.ko` ran in an emulator. Its register
  writes from the reset to "ready" are the parent's
  `packages/g2425g-gpon/tests/expected/en7523-phy.trace`. A second emulation,
  with the stock kernel around it, gave the same list. `tests/fibre-stock.py`
  makes it again from the backup.
- **Our set-up is the same**, write by write, for three start states, with these
  differences, all on purpose:
  - The pin group "pon" (0x1fa20218 bit 0) stays off. It holds GPIO 16: with it
    on, the PON block has the laser's pin and not we.
  - Register 0x404 is not written. It shapes the bursts that are sent.
  - The step at 0x4110 after "ready" is left out. It lines up the clock for
    sending.
  - No interrupt is switched on. Stock enables 0x63 in 0x5f0.
  - "Ready" is taken back after the reset, stock does it before.
- **GPON is value 0** in the low 8 bits of 0x1fb00070 (`Mode_Config_7523`).
  EPON is refused: stock's EPON set-up switches the laser on.
- **The crystal** is told by 0x1fa20254 bit 19: set means 25 MHz (stock kernel,
  `GET_RGS_XTAL_FREQ` at 0xc0117824). Ours has it: 0x0008df0e (read on the router
  2026-12-28). With a 40 MHz crystal stock does more, so the driver and the script
  refuse one.
- **The signal wire is inverted** (bit 6 of stock's setting 0x14f). Stock copies
  that bit to 0x4100 bit 29, and so do we.
- **The unit's calibration** is in the `art` volume at 0x60000, 0xa0 bytes, in
  the format the parent's driver takes. Do not copy it anywhere.
- **The kernel** has what the modules need. All steps of the plan ran with the
  real modules, kernel and script in an emulated router, again and again without
  a complaint of the kernel (`tests/fibre-vm.sh`). The hardware was made up
  there: it says nothing about the points under "Guesses".
- **For the parent's other routers** (EN7528) nothing changes, as far as a PC can
  show it: the bus, frame and optics modules are the same machine code, PHY and
  monitor write the same registers and messages before and after the change
  (`expected/en7528-rx.trace`, `expected/en7528-phy.trace`). The changed modules
  have not run on an EN7528 router.
- **The end of a run from outside.** Ctrl-C, a closed window, a lost output and
  `fibre-rx.sh stop` from a second window all end with everything unloaded. Tried
  on the PC with the image's shell, in a terminal and at many places of a run,
  not with a real SSH connection.
- **The driver does not say when the bias stays on.** When the optics chip does
  not take the switch-off, `en7571` only writes "could not switch the photodiode
  bias off" to the kernel log. It takes the 0, shows 0 mV and does not try again
  (its code, and seen in the emulator). So the script looks for that line. How
  often the real bus loses a write is not known.
- **The proof of a power cut.** Our kernel names the driver of the crash log in
  `/sys/module/pstore/parameters/backend`, and the log is there again when that
  driver starts anew. Without the driver the directory is empty and proves
  nothing. Seen in the emulator with our kernel. On the router the script has read it:
  it goes on only when the file says `ramoops`.

## Guesses, and what would go wrong

| Guess | If it is wrong |
|---|---|
| The freeze came from the resets in the dark | it freezes again. What is left to suspect first: the monitor reads the counters of what is sent about 30 times a second, stock never does that |
| 10 us after a reset the PHY answers again. Stock waits 1 us in one place and not at all in the other | a freeze with light and no lock. The step `pulse` tries it without a fibre |
| The MAC may not be read during a reset of the PHY either, as its clock could come from there. The monitor does not do it. Whether it matters is not known | nothing. If the MAC needs longer than the reset, it hangs. The step `pulse-mac` tries that without a fibre |
| The bus clock is 20 MHz. Stock writes the divider 199 and calls it 100 kHz | the bus is faster or slower, the chip may not answer |
| The pins of the bus are set by U-Boot (0x1fa20210, 0x1fa20214) | the chip does not answer |
| The bus takes our control word. Stock's `sif.ko` writes the divider, 0x320 and the enable bit to register 0x40 and leaves bit 0 clear. The parent's driver sets bit 0 and leaves bits 5, 8 and 9 clear. It works like this on the EN7528 | the chip does not answer. When the step `optics` finds no chip, look here first |
| The PHY receives with the pin group "pon" off | no signal, no sync. See "Open" |
| The MAC may be used after its reset and with GPON selected | the bus hangs, the watchdog restarts the router |
| 0x1fb00860 can be left alone. It gives 0xdeadbeef on this router (2026-12-28), as on an EN7528, where the parent's driver skips it and the PHY gets its sync. Stock clears bit 10 there without looking (`GPIO_SSR`, read from its code), and reports no bus error. That the register is not there at all is likely, not proven: it could be one that only takes writes | no sync. The script accepts exactly this value at this address, and wants it to stay. 0x1fb0092c can be read (0) |
| The PHY's two counters of sent bursts (0x434, 0x438) count on this chip, as on the EN7528. Bit 3 of 0x424 is only the command to take a reading: stock gives it before every read (read from its code), and it reads 0 afterwards (router, 2026-12-28). Unproven, and only sending could prove it. The steps `phy`, `mac` and `signal` want exactly 0 in both | they stay 0 and prove nothing. From the step `mac` on, two counters of the MAC are watched too. What keeps the light off is the pin and a laser without bias, not a counter |
| The monitor's MAC registers are where the EN7528 has them. All of them are used by stock's `xpon.ko` too | wrong counters |
| The chip's laser settings are gone after a power cut | the script stops when the laser's DACs are not 0 or its loop runs. Settings that wait for a later start it does not see |

## Before the router: what the owner decides and does

Points 1 to 5 were done on the author's router on 2026-12-28 and 29. 6 to 9 are open.
On your router each needs your yes.

1. **The image** with patch 0020 and the changed `check-image.sh`: is it wanted?
2. **One trial start** of it from bank 1, as in `way-back.md`. It writes `boot1`
   and `rootfs1` and the boot flags.
3. **Pull the fibre** out of the router. Put the caps on both ends. Nobody looks
   into the socket. It is out before every start of stock, see "The rule".
4. **Pull the power** at the right moment, see step 2 of the plan.
5. **Stay near the router** during the test, so that the plug can be pulled.
6. Have a **light meter** ready if there is one. It is the only proof that no
   light comes out.
7. Say **whose line it is** and that it may be used for this. On a line shared
   with others (PON) our light could disturb theirs.
8. Say **when a fibre may be plugged in**. Not before all steps passed without
   one.
9. Say yes or no to the step `signal`, if it comes to that (step 10 of the plan).

## The plan for the router

Stop at the first thing that is not as written. Never go on "to see".

1. **On the PC**: build the image, run `device/check-image.sh` and
   `tests/check-image.sh`. Then build the modules in the same tree:
   `tools/fibre-rx/build.sh`. They only fit this one kernel.
2. **Fibre out, caps on. Write bank 1 from stock** with `tools/try-image.sh
   --no-restart <boot.itb> <rootfs.squashfs>`. It writes and checks as always,
   sets the three flags, and does not restart. Then pull the power plug, wait
   half a minute, plug in. U-Boot starts bank 1 once. A restart would do too,
   but it leaves stock's laser settings in the optics chip, and the script then
   refuses to go on.
3. **DTTOS is up**: `boot-guard keep`, else stock comes back after 10 minutes. The
   script asks whether the start is still on trial.
4. **Copy** `dist-fibre/` to `/tmp/fibre` on the router.
5. `sh /tmp/fibre/fibre-rx.sh check`. It loads nothing.
6. **One step after the other**, each with the long word
   `--fibre-unplugged-and-power-was-cut`:

   | Command | What is new | It passes when |
   |---|---|---|
   | `fibre-rx.sh optics 1` | bus and optics chip, only read | the chip is an EN7571, its calibration fits, nothing was written, all laser values are 0 |
   | `fibre-rx.sh ddm 1` | the chip measures | supply 3.2 to 3.4 V, a sane temperature |
   | `fibre-rx.sh apd 10` | bias of the photodiode | 30 to 45.6 V, "no light", 10 minutes long |
   | `fibre-rx.sh phy 10` | PON PHY. **Short runs first, see "The next try"** | the PHY is on, its counters of sent bursts are on and stay 0 |
   | `fibre-rx.sh mac 10` | GPON MAC | state O1 or O2, no counter of sent bursts moves |

   Before any fibre come two more, `pulse` and `pulse-mac`: see "Resets in the dark".

   Every command loads what it needs, checks after every module and every 10
   seconds, and unloads everything at its end. A run takes at most 60 minutes.
   What it says is also in `/tmp/fibre-rx.log`.

   **To stop it, press Ctrl-C.** A lost connection stops it, too. Ctrl-Z does
   nothing. Ctrl-S halts the output and with it the script: **when no new line
   comes for half a minute, nobody is watching.** Then take the fibre out and run
   `fibre-rx.sh stop` from a second window. It tells the first one to stop, ends
   it after half a minute if it does not react, and unloads what is left. Only
   one run goes at a time, a second one refuses.

   When the script sees light without `--fibre-goes-in-later`, a fibre is in the
   socket. It stops and says so: take it out before anything else. It can see
   this only from the step `apd` on. It looks once more on the way down, so it
   names the light also when it stops for another reason.

   When it says **THE BIAS OF THE PHOTODIODE MAY STILL BE ON**, the optics chip did
   not take the switch-off. Take the fibre out, put the caps on, then pull the
   power plug: we know nothing else that ends it. The step has not passed (exit
   status 1), and no other step starts before the power was cut.

   When it says **The script broke off** and "all modules are out" does not follow,
   take the fibre out, put the caps on and run `fibre-rx.sh stop`. The exit status
   says nothing then. This can happen when the router has no memory left.

   A full `/tmp` stops the script, too. It says so.

   The image loads `i2c-dev`, which lets any program write to the optics chip.
   The script unloads it before it loads the bus, and stops when that fails. It
   stays out until the next restart.

   Exit status: 0 passed, 1 stopped, 2 nothing done, 3 pull the plug, 4 no sync
   with a fibre.
7. **Look at the output and the kernel log** before the next step. The script
   reads the kernel log too, but after an "Oops" it can hardly act: the router
   restarts first. A router that is suddenly gone has crashed. Never put the
   chip's registers (`debugfs`) or `pon_id` into git: they can identify the unit
   or the line.
8. **The way back**: fibre out and caps on first. Then `boot-guard stock`. Pulling the
   power leads to stock, too, unless the image can write the boot flags. When
   nothing answers after five minutes, pull the plug for half a minute: a restart is
   not a power cut (`way-back.md`).
9. **Later, with a yes of its own**, and only after all of "Resets in the dark" has
   passed once, in this start or an earlier one: the same start, steps 2 to 5. The script
   only knows what has passed since the router started, so all five steps come
   first again, without a fibre and with the long word: `optics 1`, `ddm 1`,
   `apd 10`, `phy 10`, `mac 10`. That takes about 35 minutes. Then `mac 30` with
   the long word and `--fibre-goes-in-later`. The script says when the fibre may
   go in. Wanted: light, "PHY ready", sync, frames that count up.
   **No sync is what to expect at first**, see "Open". Then the script ends with
   exit status 4, and says what the optics chip and the PHY saw.
   **Take the fibre out and put the caps on as soon as it ends**, before
   anything restarts the router. If the router crashes during this step, pull
   the fibre at once.
10. **Only if step 9 shows light and no sync, with a yes of its own**, and in
    the same start of the router: the step `signal`. It is `mac` with the
    parameter `rx_sd_inv=0`: the PHY then takes the wire that says "there is
    light" the other way round. It changes only receiving. First
    `fibre-rx.sh signal 10` without a fibre, then the same with
    `--fibre-goes-in-later`. Fibre out at the end, as in step 9.

## The next try: does `phy` still freeze?

State on 2026-12-29: `phy 1`, `phy 3` and `phy 10` have passed ("On the router"). `phy 60` is
left. The steps are written for the images of 2026-12-28 and 29. With another image the
modules have to be built for its kernel.

Without a fibre from the first to the last minute. Needs the owner's yes. Someone is
near the router. The modules fit only the kernel they were built for: build them in the
tree of the image that runs, with `tools/fibre-rx/build.sh`. They go into `dist-fibre/`.

1. Steps 2 to 5 of the plan above: fibre out, caps on, set up for one start, power cut,
   `boot-guard keep`, copy, `check`. **Keep the output on the PC**: what is in `/tmp`
   on the router is gone after a freeze. For example
   `ssh ... 'sh /tmp/fibre/fibre-rx.sh phy 1 ...' | tee phy1.txt`.
2. `optics 1`, `ddm 1`, `apd 10`, as last time. To be seen: the chip, 3.2 to 3.4 V,
   about 37 V bias, no light.
3. `dmesg | grep fibre-rx: | tail -n 3` has to show the script's lines, the last ones
   being "unload mt41p_fibre" and "pins". And the first number in
   `/proc/sys/kernel/printk` has to be above 4 (our kernel starts with 7): only then
   does a line get into the log in RAM. If one of the two is not so, stop: a freeze
   would leave no trace again.
4. `phy 1`, `phy 3`, `phy 10`, `phy 60`, in this order, each only after the one before
   has said "passed without a fibre". The freeze came after 4 minutes, so only `phy 10`
   and `phy 60` say something about it.
   To be seen every 10 seconds: "GPIO 16 high", "light: no", ready 0, sync 0. LOS 0 is
   normal here and means nothing.
5. **Stop** at the first of these: a line "STOP", light, a new line of the kernel in
   `dmesg` that is not ours, or no new line for half a minute.
6. After `phy 60` this try is over. "Resets in the dark" can follow in the same start.

**If it freezes: do not pull the plug at once.** The laser pin stays as it is, the fibre
is out, and only until the power is cut the log is there. The watchdog restarts the
router into stock. There:

    grep fibre-rx: /sys/fs/pstore/console-ramoops-0 | tail -n 5
    tail -n 30 /sys/fs/pstore/console-ramoops-0

(Not into git: the log can have addresses in it.) The last line of the script says what
it was at:

| Last line | The script was | So |
|---|---|---|
| `all looked at` | waiting | only the monitor was at the PHY. Not the script, and no reset: there was no light |
| the same, in `pulse` or `pulse-mac` | reading the PHY or the MAC without a break | a reset, a read right after one, or the many reads |
| `monitor` or `phy` | reading the monitor's status, or the PHY's registers through the driver | it was a read of the PHY, or the monitor meanwhile |
| `pins` | reading the pin's and the clock unit's registers | likely the monitor meanwhile |
| `optics` | at the optics chip's bus | that bus, or the monitor meanwhile |
| `load ...`, `switch on ...`, `unload ...` | at that | the set-up or the end of that module |

The monitor works all the time beside the script. So the line says what the script did,
not for sure what stopped the router. Then no further try with the same modules. Next
would be an image with the bus timeout, which names the address.

**If `phy 60` passes**, that speaks for the likely cause and does not prove it. There was
no reset in it, so it says nothing about the lock.

## Resets in the dark: before any fibre

State on 2026-12-29: `pulse 1` and `pulse 10` have passed on the router ("On the router").
The others were tried on the PC only.

With a fibre the PHY is reset when there is light and it does not lock, and that is what
to expect at first ("Open"). So the reset under the lock would run for the first time
with a fibre in the socket. A freeze then would end in the stock firmware, with the fibre
in. So it has to be tried without one:

| Command | What is new | It passes when |
|---|---|---|
| `fibre-rx.sh pulse 10` | `phy`, and the PHY's receiver is reset every second, in the dark. Meanwhile the PHY's registers are read without a break | as `phy`, and at every look there were new resets and new reads |
| `fibre-rx.sh pulse-mac 10` | the same with the MAC on, as it is with a fibre. The monitor's status is read, and with it the MAC | as `mac`, and the same |

They need the long word and never take a fibre. The monitor does it on the word of a
parameter, `test_dark_pulse_ms`, which is off by itself. No other step sets it, and each
of them stops when it is on. With light the monitor gives no reset in these steps, and
the script stops.

**Why something reads all the time.** A reset takes 1 ms, and the monitor cannot read
during it: it is the one that gives it. The others look at the PHY every 5 and every 10
seconds. In the emulator none of 344 resets met a read that way, so the lock was never
tried. With the reading it was 19 of 347. (The driver from before the freeze: 4 of 260,
because there the PHY's own work gave the reset while the monitor read.) With `pulse-mac`
53 of 212 resets had a read of the MAC within 1 ms after them, without the reading none.
These are numbers of the emulator. The router is faster, so likely it has more.

**How long, and how sure.** The freeze came after some 47 resets. Every second instead of
every 5 gives five times as many in the same time. That says more if each reset has the
same risk, however far apart they are (assumed). One freeze says little about how big that
risk is. Roughly, N resets without a freeze then say with 1 - 47 / (47 + N) that
something has changed:

| Run | Resets, about | How sure |
|---|---|---|
| `pulse 1` | 58 | 1 in 2. Only to see that it runs |
| `pulse 10` | 580 | 9 in 10 |
| `pulse 60` | 3500 | 99 in 100 |
| (an hour with a reset every 5 s) | (720) | (94 in 100) |

The script says at the end how many there were: take that number. If the lock did not
hold, or a read right after a reset hung, `pulse 10` would very likely show it: some 30
reads have to wait for a reset in it (emulator).

**When.** After `phy 60` has passed, not before: else nobody knows what a freeze came
from. Fibre out, caps on, from the first to the last minute. Someone is near the router.
It needs the owner's yes, like all of this. The same start of the router will do, the
script remembers what has passed. The output goes to the PC, as in "The next try".
`/tmp/fibre` has to be a `dist-fibre/` that was built for the image that runs.

1. `pulse 1`, `pulse 10`, `pulse 60`.
2. `mac 1`, `mac 3`, `mac 10`: the MAC for the first time, without resets.
3. `pulse-mac 1`, `pulse-mac 10`.

To be seen at every look: GPIO 16 high, no light, "resets" some 10 more than before,
"reads" more, too. LOS 0 and ready 0 are normal. Each only after the one before has
passed. Stop as in "The next try", point 5.

| What comes out | What it means |
|---|---|
| all of it passes | In the dark the router stands the reset under the lock, as sure as the table says. With the freeze before and `phy 60` it also speaks for the likely cause, and does not prove it. **It says nothing about a reset with light:** the receiver then works with the light's clock (guess), and nobody has tried that. So the rules for the fibre stay: someone at the plug, the fibre out as soon as it ends, and at once when the router is gone |
| `phy 60` passed, `pulse` freezes | It has to do with the resets, and the lock is not enough. Not known then: the reset itself, a read too soon after it, or the many reads, which are new in this step, too. **No fibre goes in.** Get the log as in "The next try". Next would be an image with the bus timeout, which names the address |
| `pulse` and `mac` passed, `pulse-mac` freezes | Likely the MAC cannot be read right after a reset. Then the monitor has to leave it alone for longer. No fibre before that is changed |
| "no reset of the PHY's receiver since the last look" | The PHY says "ready" or "no signal" in the dark. On 2026-12-28 it said neither. The run shows nothing about the lock |
| "nothing was read since the last look" | the same: it shows nothing |
| "LIGHT ARRIVES" | a fibre is in the socket. Take it out first |

## When something is wrong

If it says **PULL THE POWER PLUG NOW**, do that. Do not restart instead. Then
take the fibre out and put the caps on **before the plug goes in again**: the
router starts stock.

## Open

- **The pin group "pon".** It holds GPIO 16 to 21 (Linux's `pinctrl-en7523.c`).
  Likely one of them is the wire that tells the PHY "there is light" (guess).
  With the group off the PHY may then never see a signal: no sync, although the
  optics chip sees light.

  What the sister router (Nokia G-2425G, EN7528, another optics chip) showed, in
  the parent's `notes/research/gpon.md`:
  - With its pads off, the PHY did not get the wire from the optics, and its LOS
    "says nothing until RX_SD is routed to it" (12.2).
  - Without light, LOS followed the polarity bit: with `rx_sd_inv=0` it went to
    0, but the PHY did not lock (12.8). So LOS 0 in the step `signal` does not
    mean that there is a signal.
  - With the pads on and light on the fibre, sync came within 5 seconds (12.10).
    The notes have no run with light and the pads off.

  Does the PHY lock without this wire, when `rx_sd_inv=0` tells it "there is a
  signal"? Not known. That is what the step `signal` tries.

  **The group stays off.** The script stops when it is on. To switch it on is a
  question for the owner, not a step of this plan: first we have to know who
  then drives GPIO 16. 0x1fa20224 bit 16 is called "force GPIO" in Linux and may
  keep the pin ours (guess). It could be tried without a fibre and with a meter
  on the pin.
- **The freeze.** Gone without a fibre since 2026-12-29 (above). The cause is likely, not
  proven, and a reset with light in the fibre is untried.
- **Is GPIO 16 the whole truth?** A light meter would say. The EN7571's supply
  cannot be switched off as far as we know.
- Sending, registration, internet over fibre: not begun. The steps up to there, and
  how the group "pon" can be measured: `internet-over-fibre.md`.

## Tests on the PC

- Parent: `packages/g2425g-gpon/tests/run.sh`: our PHY set-up against stock's,
  the monitor's checks, the EN7528 as before. A second core looks at the PHY and the
  MAC in every way there is in the middle of a reset: it has to wait. The driver from
  before the freeze fails there. With the switch for resets in the dark: only in the
  dark, as often as it says, after the laser's checks, and not a single one without it.
- `tests/fibre-stock.py`: is that list still what stock does. Needs the backup.
- `tests/onu-stock.py`: how stock registers, for `internet-over-fibre.md`. Needs
  the backup.
- `tests/fibre-modules.sh`: the built modules, called by `build.sh`.
- `tests/fibre-rx.sh`: the script against a made-up router with many kinds of
  trouble: a lost connection, Ctrl-C at many places, a second window, a fibre
  that is still in, light together with other trouble, a bias that stays on, a
  full `/tmp`, no memory for a new program, a missing power cut. When the router
  stands still in a look, the kernel's log has to name that look. The steps with resets
  in the dark pass only when those and the reads came. It also runs the commands of step
  9 of the plan and of "Resets in the dark" as they are written here. 7 to 16 minutes with bash,
  longer with the image's shell.
- `tests/fibre-vm.sh`: the script, the modules and our kernel in an emulated
  router that loads the image's modules like the real one, with a played optics
  chip, light with and without sync, and many kinds of trouble, also a chip that
  does not take the switch-off and a full `/tmp`. When the pin goes low, the
  monitor switches the PHY off by itself. The real driver for the crash log is
  there, too. The emulated router has two cores like the real one. In the dark, with
  the PHY saying "signal" as on the router, there must be no reset at all. With light
  and no lock there must be some, and a read from the other core must never come back
  in the middle of one (`test-pulse.c`). A driver without the lock fails there. The same
  for `pulse` and `pulse-mac`, in the dark. 20 minutes on a busy PC.
- `tests/check-image.sh`: the nodes switched on, with a pin or with something
  below them are refused, other nodes of the fibre side by address or by name,
  and an image without the crash log. The real patch 0020, compiled with labels as
  OpenWrt does it, is accepted.
- `tests/try-image.sh`: `--no-restart` does all that the tool does without it,
  except the restart.
