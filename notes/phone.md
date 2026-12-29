# The phone socket

State on 2026-12-29: the drivers are built for this router and a script leads through
the first tests. **Nothing of it has run on the router.** It has run on a PC only: next
to stock's machine code, and with our kernel in an emulator with a made-up chip.
Nothing of it is in the image but three entries in the device tree, switched off.

"Confirmed" says where it was seen. "Guess" and "likely" were not. What every EN7523
router has in common is in the parent, `notes/research/fxs-en7523.md`.

## What is there

| | | |
|---|---|---|
| Line chip | MaxLinear PEF31001, one line, a relative of the Nokia's PEF32001 | Confirmed: stock's log has the chip's ID (0xac), and stock's `spi.ko` makes this name of it |
| Way to the chip | mode "CSI" of the PCM block's serial part, 0x1fbd1000 | Confirmed (stock's log and code) |
| Sound | PCM block at 0x1fbd0000, interrupt SPI 27. **Stock** has channel 0 at bit 0 of the frame | Confirmed (stock's code) |
| Where **our** channel 0 is | at bit 32, which is slot 4 in the chip, both ways. Not as stock | Confirmed that our modules set it so (emulator). That sound gets through there on this router: **guess**, until the step `sound` has passed. It did on the Nokia (parent, `fxs.md` 9.5) |
| Interrupt of the chip | none, stock asks every few milliseconds | Confirmed (stock's code) |
| Pins | GPIO 24 to 27 for clock, data and frame, GPIO 14 for the reset | Confirmed which bits stock sets (0x1fa20214 = 0x1100). Which pin does what: guess |
| Clocks | the audio PLL (0x1fa202d0), 24.576 MHz | Confirmed the value, the frequency is airoha_voip's |
| Converter for the line voltage | "IB", in the driver `IB12` | Confirmed: U-Boot's `slic_type=IB`, stock's log, and the settings file |
| Firmware of the chip | version 2.1.3, 20168 bytes, SHA-256 `779afa02…` | Confirmed, inside stock's `slic3_intel.ko` |
| Settings of the converter and the line | 498 bytes, `a3d4abef…` | Confirmed, the one of three that stock takes for `IB` |

Neither file is one of those the parent knows. The Nokia's settings must never go into
this chip, nor the other way round: they are for another converter and can destroy it.

What stock writes, from the start to the chip's name, is in `tests/phone-stock.trace`.

## The laser

GPIO 16 high holds the laser off (`board-facts.md`). The PCM block has two pin groups
that would take this pin: `pcm2` (0x1fa20214 bit 13) and `pcm_spi` (bit 16). We use
neither, and nothing of ours can switch them on:

1. The device tree entries name no pin group and no GPIO. `device/check-image.sh`
   refuses an image where they do, or where one of them is switched on.
2. The transport driver writes 0x1fa20214 with two fixed bits, 12 and 8. The build
   fails if somebody adds bit 13 or 16 (the parent's patch 010).
3. No module can ask for a pin at all, but the chip's driver for a reset pin, which our
   device tree does not give it (`tests/phone-modules.sh` looks at the built files).
4. `tests/phone-stock.py --ours` runs our modules in an emulator and fails on any write
   that reaches the pin. The same test makes both ways happen on purpose, to show that
   it would see them.
5. On the router `phone.sh` looks at the pin and at all four groups before and after
   every module and every second. It cannot make the pin high again: then only pulling
   the plug helps.

Confirmed in the emulator (2026-12-28): stock itself does not touch the pin with this
chip. It would with a second line chip, or on the SoC with stock's number 10 when its
variable `CSI_reset_gpio` were 16. It is 2 (`board-facts.md`).

## What a step can break

| Step | What is on the line | What can go wrong |
|---|---|---|
| identity | nothing | GPIO 27 is the WiFi button as well: if the phone's block pulls it low, the WiFi goes off. Else nothing we know of |
| firmware | nothing | the chip has the firmware in its RAM. It is gone when the power is cut |
| start | nothing | as before |
| calibrate | the converter starts | **with wrong settings the converter can break for good**, with its transistor and coil. Then the phone socket is dead. Whether the router lives on is not known |
| feed | about 50 V (guess), for a minute | the same. A phone or anything else in the socket |
| sound | the same, a few seconds | the same |
| hook | the same, with a phone | the phone |
| ring | up to about 100 V, 15 seconds | the phone, and whoever touches the wires |

So: nothing in the socket until the step `hook`, then a plain old phone that may break.
Never the wiring of the house, never a line of a telephone company. The fibre is out of
the router during all of it.

For the converter speaks that the settings are the board's own, that the driver compares
the name of the converter twice, and that both come from what stock uses on this unit.
Against it that we have never seen the parts on the board.

## On the PC first

    tools/phone/build.sh        # after a build of the image, makes dist-phone/

It needs the flash backup: the two files of the chip are cut out of stock's module there
and compared with their SHA-256. **They belong to the maker. Never commit `dist-phone/`
and never put them into an image.**

Tests, all on the PC:

| | What it shows |
|---|---|
| `tests/phone-stock.py --ours dist-phone` | neither stock's modules nor ours reach GPIO 16. Every register that both write ends the same, but for the ten named below |
| `tests/phone-modules.sh` | the modules load, have no pin, are for IB12, and the driver says whether the line is off (`build.sh` runs it) |
| `tests/phone.sh` | the script asks, stops and cleans up as it should, on a made-up router |
| `tests/phone-vm.sh` | the script and the real modules in our real kernel: every step, and trouble of many kinds, also a chip that dies under voltage or on the way down. In `identity`, `firmware` and `start` the chip never gets a word that switches a voltage on. There is no sound in it |

What our modules leave otherwise than stock's, up to the chip's name (confirmed in the
emulator, 2026-12-29; until then this page said that all of it is the same, which was
wrong). Both write 18 registers. Eight end up the same: 0x1fa201d0, 0x1fa20214,
0x1fa20264, 0x1fa202d0, 0x1fb00094, 0x1fb00834, 0x1fbd0000 and 0x1fbd1010. Ten do not:

| Register | Stock | Ours | Why |
|---|---|---|---|
| 0x1fbd0004 to 0x1fbd0020, the time slots | channel 0 at bit 0 | channel 0 at bit 32 | the slots of the Nokia. The PCM block and the chip get theirs from one table in our driver, so they should meet. **Guess** on this router until `sound` has passed |
| 0x1fbd0028, interrupts | 0x5828 | 0 | ours go on when the sound starts (read in our source, not run in this comparison) |
| 0x1fbd0040, DMA | on | off | the same |

If something was in them before, two more are equal only in the bits that count: in
0x1fbd0000 we clear bits (0x0980e0c0) that stock leaves, and in 0x1fa201d0 we leave bits
(all but 0xc01) that stock clears. 29 more registers of the PCM block, 0x1fbd0034 to 0x1fbd003c and
0x1fbd0048 to 0x1fbd00ac, only stock writes up to there. The test prints the whole list.

## On the router

Only with the owner's permission. From `calibrate` on the owner is beside the router and
says yes to each step.

1. An image with the device tree entries has to be in bank 1 (patch 0040). The release
   v2026.12.1 has them. With an older one `phone.sh identity` says so by itself: "the
   nodes for 'bus' do not switch on".
2. Start our firmware as always (`way-back.md`), then `boot-guard keep`.
3. Pull the fibre out, caps on. Nothing in the phone socket.
4. Copy `dist-phone/` to `/tmp/phone-test`. Nothing of it goes into the flash.
5. `sh /tmp/phone-test/phone.sh check`, then one step after the other:

       phone.sh identity  --fibre-and-phone-unplugged
       phone.sh firmware  --fibre-and-phone-unplugged
       phone.sh start     --fibre-and-phone-unplugged

   To be seen: `DXS ROM: … 1 FXS, PEF31001`, then the version 2.1.3 as
   `FW 0x2010300`, then "passed". Look whether the WiFi is still on.
6. A pause, and the owner's word. From here on there is a voltage:

       phone.sh calibrate --fibre-and-phone-unplugged --high-voltage
       phone.sh feed      --fibre-and-phone-unplugged --high-voltage
       phone.sh sound     --fibre-and-phone-unplugged --high-voltage

   Smell and heat near the phone socket: pull the plug at once.
7. With a phone that may break:

       phone.sh hook      --fibre-unplugged-phone-plugged-in --high-voltage
       phone.sh ring      --fibre-unplugged-phone-plugged-in --high-voltage

8. `phone.sh stop` takes everything away, from another window too. The pins stay with
   the phone's block until the next start, so the WiFi button may do nothing until then.
   Not together with `fibre-rx.sh`: `phone.sh` refuses then, but `fibre-rx.sh` does not
   look for the phone's modules yet.

**Is there still a voltage?** That all modules are out does not mean that the line is off.
A chip that no longer answers cannot be told from one that took the order, unless one asks
it. So the driver (the parent's patch 012, en75xx-voip r11) waits for the chip's own report
that the line is off, and then asks for its version again. At the end of each step, of
`stop`, and after Ctrl-C the script says one of these:

| It says | |
|---|---|
| "the chip has confirmed that the line is off" | the only words after a step with a voltage that mean the socket is off. It is the chip's own report: nobody measures the socket, and a broken converter could still put a voltage there |
| "no voltage was switched on" | the steps `identity`, `firmware`, `start` |
| "**THERE MAY BE VOLTAGE ON THE PHONE SOCKET, pull the power plug now**", exit status 3 | pull the plug. Do not touch the socket, plug nothing in. No step starts after that |
| none of them, for example because the window is gone | take it as the third one |

The script remembers it in the RAM only. After a restart it no longer knows, and nobody
knows whether a restart takes the voltage away. So the plug, not a restart.

If the router freezes: the log in RAM says what it was at, as with the fibre:
`grep phone: /sys/fs/pstore/console-ramoops-0 | tail` in the next start.

| If | then |
|---|---|
| `identity`: "bring-up failed", nothing answers | the chip has no clock or is in reset. Compare the registers in `/sys/kernel/debug/mt41p-phone/regs` with the trace. Guess: GPIO 14 |
| the script stops at the WiFi button | GPIO 27 reads low. Is somebody pressing it? Else the clock runs on this pin, and the button has to be taken out of the device tree while the phone is used |
| `calibrate` fails | stop, do not try it again. The settings or the converter are not what we think |
| the alarm about the voltage after a step that went well | the chip did not report "off" within about two seconds, or did not answer after it. Pull the plug. The kernel's log says which of them, but it is gone with the power: so have `logread -f` open in a second window from `calibrate` on |
| `sound`: zeros only | the time slots do not meet. The driver takes others from the device tree or its parameters (parent, `fxs.md` 9.5) |
| `sound`: no bytes | the PCM block's DMA. Stock writes 0x1fbd00a8 = 0xa0, we do not (guess) |
| `sound`: another order | `rx_byteswap` or `swap_samples` of `en75xx-pcm`, as it was on the Nokia |

## Not done

- No sound on any EN7523 yet, here or elsewhere, as far as we know.
- No phone service: Asterisk's driver and the settings page in the parent are for the
  Nokia only (`TARGET_econet`). First the sound has to work.
- In the emulator the chip is made up. That it answers our driver shows that the driver
  and the script hang together, not that the real chip does the same.
- What the chip does with the voltage when the router starts again while the line is on
  is not known. The script switches the line off first, and says so only when the chip has
  reported it.
- Whether the real chip reports it as the driver expects is a guess: read in the maker's
  driver, which works that way, and tried with the made-up chip. If it does not, the script
  gives the alarm after a good step, too: a false one, on the safe side. Then read what
  `logread -f` had shown before anybody makes the check weaker.
- How stock brings the line up after the chip's name (firmware, settings, feed) was read
  in its files and log, not recorded in the emulator.
