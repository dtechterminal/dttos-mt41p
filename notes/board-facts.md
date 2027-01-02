# MT41P board facts

Read over SSH from one running unit, the author's, on 2026-12-26, first from stock,
then from our own OpenWrt. What came later has its date. Another unit can differ, for
example in the bank that stock runs from and in the sizes of the volumes.

- **Confirmed**: read from that unit, or from its files in the backup.
- **Likely**: the evidence points that way, but does not prove it.
- **Guess**: fits other boards or the numbers, nothing here proves it.

The device tree calls the board `SUTLEJ MT41P` (`iopsys,sutlej-mt41p`,
`econet,en7523`), U-Boot calls the product "Moksha T41 PRO", hardware 1.0.

## Stock firmware

Confirmed: MayaOS `MT41P_V2.5`, built on OpenWrt 22.03.4 with iopsys parts,
target `airoha/en7523`, `arm_cortex-a7`, Linux 5.4.55. LuCI with the Argon
theme, dropbear on port 22 with a root password.

## Chips

| Part | What | |
|---|---|---|
| SoC | EN7523, 2 cores (Cortex-A53, CPU part 0xd03) in 32-bit mode, PSCI 1.1, GICv3 | Confirmed |
| RAM | 512 MB at 0x80000000 | Confirmed |
| Flash | Etron EM73E044VCE SPI NAND (ID `d5 3b`), 512 MB, 128 KB blocks, 2 KB pages, 128 bytes OOB, ECC 8 bits per 512 bytes | Confirmed. OpenWrt's kernel does not know this chip; our patch adds it |
| WiFi | MT7916: PCIe `14c3:7906` on root port 1 and its second interface `14c3:790a` on root port 0. Stock treats it as `mt7916d`, configured as ePAeLNA (external amplifiers). The word `iPAiLNA` in stock's device tree is a leftover that nothing reads | Confirmed |
| WiFi radio | MT7976 | Guess, from the name of the stock EEPROM file |
| LAN | switch inside the SoC, 4 ports, gigabit PHYs at 9 to 12. LAN1 to LAN4 = stock `eth0.1` to `eth0.4` = switch ports 1 to 4 | Confirmed from the stock files. Not compared with the print on the case |
| Fibre | EN7571 optics chip (the stock driver finds it), GPON | Confirmed |
| Phone | MaxLinear PEF31001, one line, converter "IB", see `phone.md` | Confirmed (stock's log and modules, 2026-12-28). Not seen on the board |
| USB | xHCI with two USB 2 ports and one USB 3 port, see USB below | Confirmed; the socket was not looked at |
| Serial | `ttyS0`, 115200 8N1, at 0x1fbf0000 | Confirmed; header not located |

Reserved memory in the stock device tree: 0x80000000 + 0x40000 (ARM trusted
firmware), 0x84000000 + 0x100000 (NPU), 0x8ff80000 + 0x80000 (ramoops).

## USB

Read on 2026-12-27 from the stock files in the backup, if not said otherwise.

- Confirmed on the router (2026-12-27): with our driver the controller starts
  with both root hubs, USB 2 (480 Mbit/s) and USB 3. Nothing was plugged in yet.

- Confirmed (stock device tree): host controller at 0x1fab0000, interrupt SPI
  33, PHY at 0x1fad0000.
- Confirmed (machine code of the stock kernel): the PHY has the registers of
  the AN7581, with a second USB 2 port 0x1000 higher. The stock driver resets
  nothing, switches no pin and does not choose what the USB 3 lanes carry.
- Confirmed (code in `mtd0`): the boot loader writes impedance values into the
  PHY, if the chip's fuses hold any. A reset of the PHY would lose them.
- Confirmed (stock log and machine code): before USB starts, stock switches off
  the Ethernet side of the USB 3 lanes (0x1fa81d44, 0x1fa201e4 bit 22,
  0x1fa201e8 bit 18). We do not. Look here first if USB 3 is not stable.
- Likely: USB 3 works on this chip: its clock is there, or our controller would
  not start. Some EN7523 versions have no USB 3.
- Guess: the socket always has power. Which of the two USB 2 ports goes to the
  socket is not known.

## Flash

`mtd0` `u-boot` is the first 1 MB. All the rest, `mtd1`, is one UBI.

The stock kernel and U-Boot look for vendor bad-block tables (`BMT`, `RAWB`) in
the last tenth of the flash and would hide those blocks. The stock log reports
none, and its UBI, which may write, uses all 4088 blocks of the partition, the
same number as ours (2026-12-27, from both kernel logs). So stock hides none,
and there is no such table our UBI could erase.

| UBI volume | Name | Size | |
|---|---|---|---|
| 0, 1 | env1, env2 | 124 KB each | U-Boot environment, two copies |
| 2, 3 | boot1, boot2 | 3.5 MB each | FIT image, kernel and device tree |
| 4, 5 | rootfs1, rootfs2 | 20.8, 22.1 MB | squashfs |
| 6, 7 | overlay1, overlay2 | 20.1 MB each | UBIFS |
| 8 | art | 1.5 MB | starts with 0xff: see WiFi below |
| 9 | boarddata | 4.1 MB | empty on this unit (all 0xff, read in the backup). Do not write |
| 10 | lastlog | 3 MB | UBIFS |

About 404 MB (385 MiB) of the UBI is not used by any volume. A volume
`rootfs_data` for our settings can go there: stock mounts `overlay1` and
`overlay2` by name with a script of its own, and names `rootfs_data` only in
files it does not use (read in the stock files, 2026-12-27). It is there since the night of
2026-12-28 to 29, and a start of stock left it alone. All confirmed.

Stock runs from bank 2 (`active_image=2`). Since 2026-12-29 the unit runs OpenWrt from
bank 1, and stock stays in bank 2. Confirmed.

**The state of the flash** (confirmed on the router, 2026-12-28):

- Stock and our kernel each read all 512 MB without one corrected bit or error, in
  86 and 79 seconds. 3 blocks are bad, the same 3 since the first look.
- With the new way of starting UBI (patches 0016 and 0017), where every block's header is
  read twice, our kernel found nothing odd: "a clean start". The look takes 6.4
  seconds. That was the read-only image, which wrote nothing: `boot2`, `rootfs2`,
  `art`, `boarddata`, `mtd0` and the environment had the same check sums before it, in
  it and after it.

**Writing with our own kernel** (confirmed on the router, night of 2026-12-28 to 29, with
three images built before the release). Every start was
clean, no bit was corrected, the bad blocks stayed 3, and `boot2`, `rootfs2`, `art`,
`boarddata`, `mtd0` and the environment had the same check sums after every step:

- One block of `boot1` written by OpenWrt: stock reads the same.
- The last block of the kernel's image written again by OpenWrt: U-Boot starts it.
- `boot1` written six times, and with it UBI's table of all volumes, in 43 seconds:
  stock and OpenWrt start, stock reads the same.
- The plug pulled in the middle of that, for about half a minute: stock came up. Only
  `boot1` was marked as half written, and no block was corrupted.
- The volume for the settings (`rootfs_data`, 128 MiB) made by stock: OpenWrt uses it,
  111 MB are free. A setting and a file of 3 MB were still there after a start of stock
  in between.
- **The first image that also writes the boot flags and so stays**: written to bank 1 on
  2026-12-29 at 02:55, and replaced by the release at 08:04. It found its first start good by itself
  after 103 s and set 1/1/1. Then, each time with the same check sums afterwards:
  - `boot-guard stock`, OpenWrt chosen again in stock: both came up.
  - Ten restarts in a row: OpenWrt each time, a clean start, SSH after 41 to 44 s, found
    good after about 100 s, a changed setting still there.
  - Three crashes on purpose (`sysrq c`), 93 to 127 s after a start:
    counted 1, 2, 3. After the third the flags were 1/1/0 and the next restart led to stock.
  - `sysupgrade` with a file cut off at 9 MB: refused, nothing changed. With settings: they
    stayed. With `-n`: they were gone. Both times bank 1 held exactly the image.
- Seen 7 times in these 18 starts, harmless: for a few seconds after a start the computer on
  the LAN had no way to the router. Its port goes down once more while OpenWrt sets up the
  network, and the computer then asks for its address again (the second part is a guess).
- Seen once, not explained: after a restart the memory for the log of the start before
  was not readable (3 times "uncorrectable error in header"), although the restart took
  no longer than others. The other restarts of this night kept it.

### The release v2026.12.1

Confirmed on the router on 2026-12-29 with exactly the files of the release (check sums in
its `SHA256SUMS`). After every step
`boot2`, `rootfs2`, `art`, `boarddata`, `mtd0` and the environment had the same check sums
(apart from our own four variables), every start was clean, and no bit was corrected.

- **First install** out of the running stock firmware with `tools/try-image.sh`: found good
  by itself after about 100 s, 1/1/1. Bank 1 held exactly the two files. The first start after
  stock did not count as a crash any more.
- **`sysupgrade` with the release's file**, with settings: they stayed, bank 1 as before.
- **Three restarts**: OpenWrt each time, SSH after 41 to 61 s.
- **Three crashes on purpose** (`sysrq c`): counted 1, 2, 3, OpenWrt came back each time.
  After the third the flags were 1/1/0, the next restart led to stock, and stock was healthy.
  OpenWrt chosen again there: found good, the setting still there.
- **Hardware NAT, plain IPv4**, one computer on one socket, the router sending its
  connections back to it: 927, 937 and 937 Mbit/s down over one connection, 929 over
  eight, 932 up, the CPU idle, 300 MB came through unchanged. The same as the image before.
- **WiFi on both bands** for five minutes, WPA2/WPA3, channels 1 and 36: no error in the log,
  the chip at 75 to 77 °C. No device was connected: the phone was not there. So the speeds
  under "WiFi" are from earlier images.
- The web UI's first page answers.
- **A start cut off** by a hard reset (`sysrq b`) 51 s after it began, the flags at 1/1/0:
  stock came up. OpenWrt chosen again there: found good.
- **An upgrade cut off** in the same way while it wrote `rootfs1`: stock came up, `rootfs1` was
  marked as half written, no volume was corrupted. The release installed again from stock:
  found good, bank 1 held exactly the two files.
- **The power cable pulled** while OpenWrt was at rest, for at least half a minute: it came up again, on
  trial as after every start, and was found good. Not tried with the cable: an upgrade.

### Two days in use

Confirmed on the router, 2026-12-29 to 2026-12-31, read from its log and a measurement every ten
minutes. The image is a build of the source of v2026.12.2 (named `dev-29afb076e8`), put there with
`sysupgrade` from v2026.12.1, settings kept.

- 49 hours without a restart, as a WiFi access point behind another router, cable in lan4. So NAT
  had nothing to do.
- Seven devices on WiFi, up to six at once, about 28 GB received from the cable.
- WED on. No crash or reset of the WiFi chip in the log, `chip_lost` stayed at N. How much of the
  traffic went through the hardware was not looked at.
- CPU 68 to 72 °C.

## Starting

Confirmed from the U-Boot environment (U-Boot 2022.04, built 2023-12-29):

- It reads the FIT from `boot<bank>` to 0x81800000 and starts the
  configuration named by `boardid`: `en7523-sutlej-mt41p`. Then it points the
  kernel at `rootfs<bank>`: volume number bank + 3, squashfs or UBIFS.
- `bootdelay=-2`: it does not stop for a key on the serial port.
- **Fallback**: with `boot_try` below 0 it just starts `active_image`. With
  `boot_try` above 0 it counts down and starts. At 0, when `active_image` is
  still `new_image`, it goes back to the other bank. Seen working four times on
  2026-12-26, after a rejected image, a test program and a stopped OpenWrt. So a new bank is written
  with `boot_try=1`, `active_image` and `new_image` set to it. Stock sets
  `boot_try=-1` once it is healthy. Ours must not, see `way-back.md`.
- **Watchdog** (confirmed 2026-12-26, measured by code of ours that U-Boot
  started): registers at 0x1fbf0100, not running when U-Boot starts the image.
  It counts 125,000,017 ticks per second, half the bus clock, so 34 s is the
  longest it can wait. When it runs out the router restarts and the fallback
  acts. The trusted firmware uses it for every normal restart, too.
- The fallback needs a restart to act. The boot guard in front of our kernel
  starts the watchdog, so a kernel that hangs restarts by itself. Tried by
  stopping the feeding in a running OpenWrt: stock was back 94 s later.
- **Reserved memory** (confirmed): U-Boot's table for it takes 8 areas,
  its own included. With the 7 of OpenWrt's EN7523 device tree it says "device
  tree - allocation error" and restarts. Stock has 3, ours 2.
- **Size limit** (2026-12-26, from the U-Boot binary): the unpacked kernel must
  be smaller than 16,777,216 bytes. The size of the `boot` volume is no hard
  limit: stock's own upgrade script truncates and resizes the volumes.
- **Load address**: our kernel needs 0x80208000. The image is loaded to
  0x80200000, where the 32 KB of the boot guard sit in front of it. Confirmed.
- **Lost environment** (from the U-Boot binary): with both copies gone it
  starts bank 1 with the configuration `en7523-sutlej`. Our FIT has it since patch 0015,
  and `device/check-image.sh` wants it there (tried in the emulator only, 2026-12-29).
- **Trusted firmware**: BL2 has the text "Press x to update firmware". Perhaps a
  way back over serial. Not tried.
- U-Boot's own update script (`update_itb`) takes a FIT with images named
  `boot` and `rootfs` by TFTP (own address 192.168.1.1, server
  192.168.1.100, file `image.itb`) into the other bank. It sets
  `boot_try=1`, `active_image` and `new_image` to that bank.
- The stock FIT image holds one LZMA kernel (load/entry at 0x80088000),
  multiple device trees for the SUTLEJ family (mt41p, mt41e, mt41, etc.),
  a U-Boot meant to run from RAM (`u-boot-ram`, `config-ram-uboot`)
  and configurations selecting them by name. U-Boot picks `boardid` =
  `en7523-sutlej-mt41p`. No signature nodes. Confirmed 2026-12-26.
- **Stock upgrade path** (`/lib/upgrade/iopsys.sh`): the stock sysupgrade
  writes `boot` and `rootfs` FIT components to the other bank's UBI
  volumes using `ubiupdatevol`, optionally updates U-Boot if a newer
  `bootloader` component is in the image, sets `boot_try` and
  `active_image` via `fw_setenv`, then cleans the other bank's overlay.
  The FIT is checked with `fdtextract` for an `id=IOPSYS` property and
  SHA-256 hashes; signatures are checked with an RSA key in
  `/usr/share/sysupgrade/firmware.pem` (the last 256 bytes of the image).
  The init script `/etc/init.d/ack_boot_success` (START=99) sets
  `boot_try = boot_try_max` once the system is healthy. On this unit
  `boot_try_max=-1`. Confirmed 2026-12-26.

Confirmed (2026-12-26): U-Boot does **not** insist on a FIT signature. It starts
our images, which have none.

**Starting from RAM**: no proven way. U-Boot takes no key, and the stock kernel
has the kexec system call but no tool for it. An image with a RAM file system
has to be written to `boot1` like any other.

**Crash log** (confirmed 2026-12-26): RAM keeps its contents over a restart.
Stock and our kernel use the same 512 KB at 0x8ff80000, so after a restart stock
shows the log of our kernel in `/sys/fs/pstore/console-ramoops-0`, and the other
way round. After a power cut it was lost on 2026-12-26. After a short one on
2026-12-27, 18:12, it was still there. So an empty one says that the power was cut, and
a full one does not say that it was not.

The console log is written over by each start. The record of a panic is not: one from 14:50 was
still the same at 18:14, after two freezes, ten starts of the loop and that power cut.

**A restart does not reset the WiFi chip** (confirmed 2026-12-27, 17:49, once): after a
freeze in a test of the WiFi offload the watchdog restarted the router again and again.
U-Boot did start stock's kernel from bank 2, but the registers of the MT7916 did not
answer, and that kernel got stuck on them. Pulling the plug helped at once. What had
brought the chip there is not known. See "If OpenWrt does not come up" in `way-back.md`.

**U-Boot's own UBI** (2026-12-27, the router's U-Boot in an emulator with a made-up
flash, so likely on the router, too): it attaches the flash at every start before any
kernel does. It erases blocks whose header it cannot read or that a power cut has left,
and finishes the removal of a volume. Of two copies of the volume table it takes the
good one. It has the fastmap built in. The logs of 19 starts show none on the flash.

**The flash as our earlier images have seen it** (read in the kernel logs of the router that
were kept, 2026-12-28): no line about corrected bits, no block that could not be read, and
no block was erased more than 3 times. The first look through the flash takes 2.9 s.
`boot2` and `rootfs2` are filled to their last block (from the backup). How often the chip
is read wrong is not known: those images did not look twice. Those that do found nothing
odd in any start until 2026-12-29 ("Writing with our own kernel" above).

The U-Boot environment also holds identity data: `ethaddr` (the base MAC),
`nummacaddrs=10` (10 sequential MACs), `gponsn` and `serial_number` (GPON
serial). These are in `backups/` and must not be committed.

## Lamp and buttons

One window with four LEDs behind it, as the photo from 2026-12-26 shows.
Confirmed from `/sys/kernel/debug/gpio` and the stock scripts unless noted.

| GPIO | Name in stock | |
|---|---|---|
| 0 | reset button | active low |
| 1 | blue:wps | low lights it |
| 4 | red:los | high lights it |
| 8 | WPS button | active low |
| 10 | orange:system | the amber LED. Guess: **low** lights it, the opposite of the stock device tree |
| 11 | green:status | low lights it |
| 16 | pon-tx-power | the laser, see below |
| 27 | WiFi button | active low |

OpenWrt's GPIO driver for this chip has no interrupts, so the buttons have to be
polled (`gpio-keys-polled`).

| Lamp | Meaning in stock |
|---|---|
| amber | starting. Blinks while the fibre link is being set up |
| red | no Internet |
| white (red, green and blue together) | the WAN has an IPv4 address and the fibre link is up |
| blue, blinking | pairing |
| red, blinking | factory reset |
| white, blinking | WiFi pause |

Why the level for amber is a guess: the pin was high while the lamp was plain red, stock keeps
it high in every settled state, and U-Boot drives it low with the other three
off. Watching one normal power-on would settle it.

## Pictures

What the web UI shows of this router, in `device/files/www/luci-static/`. `maker.json`
says whose logo and which model they are; the rule is in DTTOS-wrt-main
(`configs/feed-patches/cortex/210-makers-look.patch`).

- The logo is GX Group's, from their own page: `https://www.gxgroup.eu/static/media/logo.7d25953d.svg`,
  an SVG of one orange disc (`#fd6a02`) and four white shapes, without anything else in it.
  `logo.svg` (the sign in the corner, `favicon.ico`) has the disc and the letters.
  `brand-logo.svg` (the top bar, the sign-in page) has the letters alone: the top bar is 17 px
  high, and in the disc they would be 6.
- The router is GX Group's product picture, from the owner.

Both belong to GX Group. They show which router is meant.

## The laser

From the stock kernel modules (`tcledctrl_stub.ko`, `phy.ko`), 2026-12-26. No
light was measured.

- GPIO 16 **low** switches the transmitter on, **high** switches it off. Our
  device tree drives it high from the moment the GPIO driver starts.
- Keep that entry `GPIO_ACTIVE_HIGH` with `output-high`. With stock's active-low
  flag the same entry would drive the pin low.
- U-Boot leaves the pin an input that reads **high**, which is off (confirmed
  2026-12-26, read before our code touched it, after a warm restart). Our boot
  guard then drives it high before the kernel starts, and the kernel keeps it so
  (`gpio-16 out hi`). What the pin does before U-Boot was not measured.
- Stock's voice driver `spi.ko` has a code path that pulses the pin low. Do not load
  it. Confirmed in an emulator (2026-12-28, `tests/phone-stock.py`): it takes that path
  only when its variable `CSI_reset_gpio` is 16, and only on the SoC with the number 10.
  The variable is 2 in the module's data, stock's log says "SPI_Reset 2" too, and with 2
  no GPIO is pulsed, whatever the number (emulator, 2026-12-29). That this SoC has the
  number 12 is a **guess**: airoha_voip's documents say so, stock's kernel reads it from
  0x1fb00064 (upper half), and nobody has read that on this unit. There is a second way
  to the pin: with two line chips it switches the pin group `pcm2` on, which holds GPIO
  16. This board has one.
- The pin groups that hold GPIO 16 (Linux's `pinctrl-en7523.c`): `pon`
  (0x1fa20218 bit 0), and on the phone's side `pcm2` (0x1fa20214 bit 13) and `pcm_spi`
  (bit 16). All three stay off.
- Confirmed on the router, 2026-12-27, our firmware after a warm restart from
  stock, registers read: the pin group `pon` is off (0x1fa20218 = 0), GPIO 16 is
  an output (0x1fbf0220 bits 1:0 = 1, 0x1fbf0214 bit 16 = 1) and reads high
  (0x1fbf0204 bit 16). Nothing forces it to be a GPIO (0x1fa20224 = 0). So with
  the group off the hold is real. With the group on nobody has tried it.
- Giving the pin group `pon` to the fibre block later may take the pin away from
  the GPIO block, and with it our hold on the laser. Stock switches the group on
  and still drives GPIO 16 as a GPIO. Nothing was found in it that sets 0x1fa20224
  (its code, 2026-12-29). Linux 6.18's pin driver never sets it either. How to
  measure who has the pin: step 3 of `internet-over-fibre.md`.
- **Stock lets the pin go for 1 to 2 ms at its start**, 42 to 50 seconds after its
  kernel started, with the group `pon` on. Confirmed in its log of three starts, all
  three without light coming in. Whether light comes out then is not known (step 3 of
  `internet-over-fibre.md`).
- After a warm restart the EN7571 may still have the settings stock gave it. So for
  every test of the fibre side: unplug the fibre and start by pulling the power, not with
  `reboot`. The install does restart with `reboot`: nothing in that image touches the EN7571,
  the fibre is out and the caps are on.

## WiFi calibration

Confirmed (2026-12-26, from the backup and the stock driver): the `art` volume
has MT7916 EEPROM data at offset 0xc0000 (4096 bytes, starts with chip ID
`0x7916`), and stock **does** use it: it copies 208,896 bytes from there, the
EEPROM first. An earlier version of this note said the opposite.

The data differs from stock's ePAeLNA template in 41 bytes. That these are
measured for each unit is a guess. Its MAC fields hold the template's
placeholder. Our device tree reads the EEPROM from `art`. Never use an iPAiLNA
file on this board.

The `art` volume also has a few dozen bytes at offset 0x60000 that look like
calibration of the fibre optics (the EN7571 driver logs "FLASH matrix got" at
boot). The `boarddata` volume (4.1 MB) is empty (all 0xff).

## MAC addresses

Confirmed (2026-12-26): the base address and a count of 10 are in the U-Boot
environment (`ethaddr`, `nummacaddrs`), and U-Boot passes `ethaddr` on the
kernel command line.

| Address | Used by stock for |
|---|---|
| base | LAN |
| base + 1 | WAN |
| base + 2 | WiFi 2.4 GHz |
| base + 3 | WiFi 5 GHz |

## Flash backup

A complete read-only backup was taken on 2026-12-26 into
`backups/flash-2026-12-26/`: mtd0 (u-boot, 1 MB via `nanddump`) and all
11 UBI volumes (via `dd`). The SHA-256 of all 12 was computed on the router as
well, and all match the local copies. 3 bad PEBs noted by UBI.

## Fibre at the time

The `wan` interfaces were down. Without light stock reports ONU state O1 and
-40 dBm.

**Stock's fibre status can be missing after a start** (confirmed 2026-12-28).
`ubus call xpon status` comes from `/userfs/bin/ponmgr_cfg`. At its start that program
asks `fwbank dump` and waits 2 s for the answer (read from its code). The answer took 1.6
to 1.8 s on a router at rest, because the script mounts the other bank to read its
version. In a busy start it takes longer, the program ends with 255, and after six such
starts procd leaves it alone (`xpon::ponmgr_cfg s in a crash loop` in the log). Seen in
the first start without the WiFi driver. In earlier starts the status was there, so it is
a race; that the missing driver makes it more likely is a guess. Started again by hand 11
minutes later (`start-stop-daemon -S -b -x /userfs/bin/ponmgr_cfg`) it was there in 3 s:
O1, -40 dBm, laser off, and GPIO 16 did not change.

**With a half written `rootfs1` it is missing in every start** (confirmed 2026-12-29, two
starts out of two after an upgrade that was cut off). Stock keeps the version of the other
bank in `/tmp/fwbank/1`, but only when it could mount that bank. With `rootfs1` half written it
tries twice in each answer, and three answers took 2.7 to 2.8 s. Whether the fibre works without
the program was not tried. It ends when `rootfs1` is whole again. `tools/try-image.sh` needs the
program to know that the fibre is dark, and at first refused to install in this state. Now it puts
two empty files there, `iop_version` and `iop_version_sw`, in RAM, before it starts the program
again. With them it came up on the router, and the release was installed.

## First start of our own OpenWrt

2026-12-26, plain OpenWrt with Linux 6.18.68, no settings kept:

| Part | |
|---|---|
| Flash | chip recognised, UBI attached read-only, 3 bad blocks as in stock |
| Ethernet | all 4 LAN ports found, a computer on `lan1` at 1 Gbit/s. Speed not measured, the other three not tried |
| WiFi | both bands found, EEPROM read from `art`; a receive-only scan saw many networks on both bands. Sending: see "WiFi" below |
| PCIe | both links start at 2.5 GT/s. Retraining them once gives 5 GT/s, what stock uses |
| Lamps, buttons | found by the kernel; not looked at, not pressed |
| Watchdog | taken over from the boot guard, fed by procd, fires when it is not fed |
| Laser | GPIO 16 is an output and high |

## First start of DTTOS

2026-12-27, Linux 6.18.71, no settings kept. SSH answers 118 s after the restart
was asked for.

| Part | |
|---|---|
| Web UI | the setup page opens after the first login; 22 pages opened in a browser without an error |
| PCIe | both links retrained by the kernel to 5 GT/s |
| MAC addresses | LAN base, WiFi base + 2 and + 3, as in stock |
| Lamp | red without Internet (read from the kernel, not looked at) |
| Memory | 372 of 505 MB free |
| Laser | GPIO 16 is an output and high |

Speed, `lan1` at 1 Gbit/s, one computer (TCP, Mbit/s of data):

| | Mbit/s | CPU busy |
|---|---|---|
| computer to router | 892 to 898 | 74 to 85 % |
| router to computer | 837 to 845 | 72 to 75 % |
| NAT, one connection, software flow offload | 900 to 922 | 96 % |
| NAT, 8 connections, software flow offload | 763 | 81 % |
| NAT, one connection, without offload | 490 | 94 % |

The NAT test sends from the computer to the router, which sends it back to the
same computer through the same socket. So each frame passes the socket twice,
and the computer does both ends. Two sockets may be faster.

Under load for 20 minutes (NAT both ways, about 900 Mbit/s together, 220
transfers of 300 and 600 MB): no transfer failed, no message in the kernel log,
free memory the same at the end.

Which CPU does the receive work, same test, Mbit/s:

| Ethernet threads | other CPU work (`rps_cpus`) | NAT, 1 connection | NAT, 8 connections |
|---|---|---|---|
| on any CPU, the default | CPU 1 | 895 to 913 | 757 |
| on any CPU | not moved | 844 to 894 | 598 |
| all on CPU 0 | CPU 1 | 754 to 774 | 723 |
| receive on CPU 0, send on CPU 1 | CPU 1 | 662 to 691 | 693 |

So OpenWrt's packet steering stays as it is. A patch that ties the threads to
CPU 0 was slower and is not used.

### What the CPU cannot do

**No NEON, no floating point unit, no AES instructions.** Confirmed on the router,
2026-12-27, with a module that asks the CPU: on both cores the bits in `CPACR`
that switch the unit on stay 0 after they are written, while `NSACR` (0xc00) allows
it. ARM sells the Cortex-A53 with and without that unit. `ID_ISAR5` (0x00010001)
has CRC32, and neither AES nor SHA. So no kernel option can bring them.
WireGuard already uses the kernel's ARM code that needs no NEON
(`CRYPTO_LIB_CHACHA_ARCH`, `CRYPTO_LIB_POLY1305_ARCH`; read in the config).

### What the chip offers and what we use

Looked through on 2026-12-27: the CPU's own registers (read on the router),
stock's device tree, our kernel configuration.

| Part | Ours | |
|---|---|---|
| Clock | 950 MHz, the most it can do | measured on both cores; U-Boot says `armpll(500~950MHz)` |
| Caches | 32 KB data and 32 KB code per core, 128 KB shared | on, prefetch at ARM's default |
| Both cores | used | all busy interrupts arrive at CPU 0, but the packet work runs in threads that move freely |
| Hardware NAT, checksums, splitting of large packets | used | |
| WiFi to cable | CPU | NPU at 0x1e800000 and WED at 0x1fa02000 are in stock's device tree |
| Encryption | CPU | EIP-93 at 0x1fb70000, interrupt SPI 44, not used |
| Random numbers | software only | generator at 0x1faa1000: patch 0018, a module that is not loaded. Tried 2026-12-27: it runs, but its numbers are poor, see below |
| CPU temperature | read | patch 0019, works on the router since 2026-12-27, see below |
| Flash | DMA, 6.3 MB/s, one core busy meanwhile | the driver waits in a loop instead of for the interrupt. Only matters at the start |
| CRC32 instructions | not used | the kernel ties them to NEON on 32-bit ARM. Only for checks of the flash |
| Traffic shaping in hardware | not used | the Ethernet driver has it (HTB offload). SQM uses the CPU |
| Copy engines (0x1fb30000, 0x1fa01800) | not used | no use for them here |
| PCIe | 5 GT/s, one lane per port | the WiFi chip could do two lanes, the board uses one lane on each of two ports |

### Random generator and CPU temperature

Read on 2026-12-27 from the machine code of the stock firmware: kernel,
`thermal.ko` (it calls itself 7523.3.20210910) and BL2, the boot loader's first
part in `mtd0`. `tests/soc-stock.py` runs that code next to our drivers and
compares. The finished image's modules also load in an emulated router with
made-up registers. "Confirmed" below means: seen in that code. What was seen on
the router is marked as such.

**Stock uses neither.** Its `thermal.ko` is not in the list of loaded modules in
the survey of 2026-12-26, and no start script and no file in `modules.d` names it.
The functions that switch on, start and read the generator are in stock's kernel,
but nothing calls them.

#### Random generator (patch 0018)

**On the router, 2026-12-27:** the module loads by hand without a hang, passes its
health test and delivers. The numbers are not good enough. In 4 MB, all 1,677
blocks fail the FIPS 140-2 poker test and 563 the monobit test, 153,791 of the
1,048,576 words are repeats (128 would be normal), and patterns with a period of
11 bits (0x745d1745) come up most. The same test passes for the PC's generator.
This is raw noise from oscillators, not a finished random source. It stays
unloaded: Linux has its own numbers ready 10 seconds after the start without it.
Not tried: other settings of 0x804, and the output behind the DRBG (0x838, 0x83c).

0x1faa1000, SPI 35. Confirmed, 2026-12-27:

- Registers stock's functions use: 0x800 bit 0 (ready), 0x804 (control),
  0x824 bit 7 (data valid), 0x828 (raw data), 0x81c (written in the interrupt
  handler), 0x838 and 0x83c (data that went through a DRBG), 0xc00 bit 0 (which generator
  raised the interrupt). The first four are used as in OpenWrt's driver for the
  EN7581.
- Stock's start value for 0x804 is 0x80010002: on, raw data, and bit 1, which the
  EN7581's driver does not set.
- Stock waits up to 10 ms for 0x800 bit 0 and for 0x824 bit 7. So does our
  driver, it was 1 ms.
- **Its clock is off.** BL2 clears 0x1fa201e4 bit 3, 0x1fa201e8 bit 21 and
  0x1fa201ec bit 0 on every start. Stock's kernel has a function that sets these
  three.
- Its reset lines are in 0x1fb00830, 1 means held: stock's interrupt handler
  pulses bit 12 for this generator and bit 11 for a second one at the start of the
  same block. Stock's start sequence touches neither. Our driver releases both
  after the clock is on and before it touches a register.
- OpenWrt's driver waited 1000 seconds instead of 0.1 for a health test that does
  not end, a wrong unit. Built into the kernel, that would have held up the start.

Guess, taken over from the EN7581's driver and nowhere in stock's code:

- 0x808 (software reset), 0x818 (interrupt enable and mask), 0x824 bits 16 to 18
  (health test), and the counter in 0x800 bits 15:8 that has to reach 0x80. If the
  health test or the counter is different here, the driver gives up with an error
  after 0.1 s.
- That the mask bit in 0x818 stops the interrupt. Our driver does not use the
  interrupt for that reason.
- That bit 1 of 0x804 selects the noise source.
- That the reset lines are already released when Linux starts.

Not known:

- What a read of 0x1faa1xxx does with the clock off. It may hang the bus: do not
  try.

**The module is not loaded at the start.** Should the first access hang the bus,
it would do so at every start. `device/check-image.sh` refuses an image that loads
it by itself. To load it by hand:

    modprobe airoha-trng
    cat /sys/class/misc/hw_random/rng_current    # wanted: 1faa1000.rng

Without a health test, "Timeout waiting for Health Check" is in the log and the
router runs on. If the data stops later, that is in the log once.

#### CPU temperature (patch 0019)

**On the router, 2026-12-27:** chip version 2, offset 0x84e9, so this unit is
calibrated. 71 °C idle, 73 °C after 5 seconds with both cores busy and no more
after 40, 71.6 °C 5 seconds later. The WiFi chip's own sensors said 77 °C at the same time.
Whether the value is exact is not known, there was nothing to compare it with.

ADC in the block at 0x1fa20000. Confirmed, 2026-12-27:

- T in °C = 30 + (ADC - offset) / steps. 20.1 steps per degree when the lower
  half of 0x1fb0005c is 2, else 19.5. The EN7581 has 56.45.
- The offset is the lower half of 0x1efbdf20 (the EN7581 has it in the upper
  half). BL2 copies it there from fuse bits 648 to 663, if fuse bit 0x6a is set.
  If it is 0, stock takes 0x878d (version 2) or 0x7aa7 (others).
- Start: 0x1fa2029c bit 0 on, 0x1fa20264 = 0x80 (unlock), 0x1fa202ec bit 7 off
  and on, then its bits 6:0 = 0x70. The result is in 0x1fa202f0. With 0x71 or
  0x72 the ADC measures supply voltages instead.
- **Never write 0x1fa202e8 and 0x1fa20298:** they belong to the control of the
  core voltage.
- If `thermal.ko` were loaded, its upper threshold would be 120 °C and the lower
  one 110 °C (90 and 80 degrees above the 30 °C of the offset). It changes the
  core voltage at the upper one, and again at the lower one. Without the
  calibration it switches the thresholds off. We have no such reaction, and no
  limit that switches anything off.

The setup page shows no CPU temperature. It is in
`/sys/class/thermal/thermal_zone0/temp`, in thousandths of a degree. The module is
loaded at the start.

An OpenWrt tree that was built before these two patches leaves both modules out
without a word: delete `tmp/info/.targetinfo-airoha` once before `make defconfig`.
`device/check-image.sh` looks for both.

### Hardware NAT

Confirmed on the router, 2026-12-27, with patch 0014. It works when
`/etc/econet-ppe` says `on`, which is the default since 2026-12-27
(the owner's choice); the setup page has a switch for it. Same test as above:

| | Mbit/s | CPU busy |
|---|---|---|
| 1 connection, software | 913 to 921 | 96 % |
| 1 connection, hardware | 936 | 0 % |
| 8 connections, software | 627 to 793 | 80 % |
| 8 connections, hardware | 930 | 0 to 1 % |

- The table has 256 entries of 80 bytes in the chip and 16,384 in RAM. The chip
  writes nothing behind the table (checked with a pattern).
- Not every connection gets a place: about 85 % of the directions at 100
  connections, 60 to 70 % at 200 to 400. The others go through software, no
  transfer failed. Stock's table has 512 entries.
- **The chip does not count per connection.** Of the counters that older chips
  have at 0x1fb52000, only the first group exists. The usage per device is too
  low with hardware NAT on.
- Switching it off and on during a download does not break the download. The
  hardware lets go of a connection 1 to 2 seconds after the switch (four tries,
  once more than 3). Traffic shaping (SQM) switches it off within three seconds.
- Fewer receive interrupts (`ethtool -C eth0 rx-usecs 80 rx-frames 32`) make no
  difference to the speed in software. Left off.
- The first image with it on by default, started 2026-12-27 with untouched
  settings: on by itself, 927 to 937 Mbit/s both ways with the CPU at 0 to 1 %.
- One hour at 938 Mbit/s: 420 GB in 1,911 transfers, none failed. CPU idle, free
  memory steady, nothing in the kernel log. The WiFi chip's sensors showed 75 to
  77 °C at the end, with no WiFi network on (their limit is 110 °C).
- With both access points up (no client on them), 2026-12-27: the firewall's
  fast path lists them and keeps its hardware flag, wired NAT still does 919 to
  934 Mbit/s with the CPU at 1 to 2 %.
- The packet buffer has 1280 pages, and the driver reserved 2304 of them. Patch 0021 ends
  that. Read on the router with it, 2026-12-27 (`tools/pse-regs`): 0x1fb5008c = 0x500 (the
  size), 0x1fb50090 = 0x2b4 (low limit and all reservations), 0x1fb50094 = 0x01e001f4
  (middle and high limit).
- The image with patch 0021 against the one of the same morning without it, Mbit/s,
  2026-12-27. No drops in either, so it does no harm that can be measured, and no good:

  | | Hardware, without | with 0021 | Software, without | with 0021 |
  |---|---|---|---|---|
  | 1 connection | 937 | 928 to 938 | 907 to 919 | 891 to 916 |
  | 8 connections | 929 | 926 | 642 and 650 | 628 and 631 |

- Not tried on the router: a WAN on another socket (no second cable).

#### IPv6, PPPoE and VLAN tags (patches 0032 to 0034)

**Confirmed on the router, 2026-12-29**, with the files of v2026.12.1 and `tools/nat-test.sh`, one
cable, the Mac as provider and as computer: VLAN 100, PPPoE, and both, each with IPv4 and IPv6.
Every TCP case had 930 Mbit/s (all that was sent), no packet lost or wrong, the CPU at 0 to 4 %,
both ways of the connection in hardware. UDP from the provider: the same. UDP to the provider: the
same with a VLAN tag; into PPPoE, where it stays in software, 317 to 527 Mbit/s with the CPU at 95 to
97 %. Fragments, IP options and a missing UDP checksum came through whole. Plain IPv6 needs the
second cable and was not measured.

**The length limit, confirmed the same day** (`nat-test.sh limits`): of the seven only number 1
counts, both ways. It compares the IP packet plus 14 bytes, plus 22 into PPPoE; a VLAN tag is not
counted. Longer packets go to the CPU, none was lost. `PPE_MTU_DRP` holds 0. With limit 1 at 1514
(set by hand) and UDP allowed, all PPPoE cases had 930 Mbit/s, and packets that are too long were
split or answered with "too big, 1492". The driver of v2026.12.1 sets 1538: too wide for UDP into PPPoE, which it therefore leaves in
software. Patch 0037 sets 1514 and gives it to the hardware. An image with it runs on the router since
2026-12-29 and shows both values. **Its speed for UDP into PPPoE was not measured yet**, only the
same values set by hand. Stock writes 2000, 2004 up to 2024 into the seven limits.

**Full-size frames with a VLAN tag (1518 bytes) did not reach the test program**, with hardware NAT
or without. The Mac's network adapter counted 1.4 million receive errors in that case, so the router
sends them. The other way, from the Mac to the router, is likely the adapter too; not proven. The
figures above with a tag are therefore from packets of 1496 bytes, 1488 with PPPoE.

**Hardware NAT goes off by itself after a crash or a forced restart** (`/etc/econet-ppe`), as
intended. Seen on 2026-12-29 after our own `sysrq b`. Only `on` in that file and a restart of
`mt41p-hwnat` brings it back.

Where a connection goes with these patches, as the driver's test on the PC shows it
(2026-12-28):

| WAN | to the provider | from the provider |
|---|---|---|
| plain, one VLAN tag, two VLAN tags; IPv4 and IPv6 | hardware | hardware |
| PPPoE, also with one VLAN tag; TCP | hardware | hardware |
| the same, UDP | software; hardware with patch 0037 | hardware |
| PPPoE with two tags, an 802.1ad tag, NAT of IPv6, DS-Lite, 6rd, WireGuard, GRE | software | software |

The same test shows that fragments and packets with IP options or IPv6 extension
headers make no entry of their own. What the chip does with such a packet when its
connection is in hardware already is a guess, see below.

Together with hardware NAT to WiFi (off by default), on the PC, 2026-12-29: behind a plain
WAN, one or two VLAN tags and PPPoE a download to a WiFi client gets the entry that it has
without tags, and connections by wire get the entries that they have without WiFi.

Confirmed on the PC, 2026-12-28, with stock's hw_nat.ko in an emulator
(`tests/hwnat-stock.py`, 14 entries):

- Without IPv6 the entry of stock (64 bytes) and ours (80 bytes) are the same.
- The first VLAN field is the outer tag with its priority, the second the inner one.
  Two bits give the kind of the outer tag: 1 is 0x8100, 2 is 0x88a8. We had the
  number of tags there and the two tags the wrong way round.
- The PPPoE session has a field of its own, also for IPv6. The type field holds the
  tag for the switch as the module gets it, also when there is a VLAN tag.
- The whole TOS byte of the packet that made the entry goes into it. We put in its
  upper six bits (DSCP) and leave the two for ECN 0.
- For IPv6 stock keeps the source address in a table beside the entries. Ours is in
  the entry itself, which only the 80 bytes have room for.

Read in stock's `eth.ko`, 2026-12-29, not run: `macEN7512STagInsert()` makes that tag,
and its normal path sets bit 15 for every frame, with a VLAN tag or without. We left
the bit out when there was a VLAN tag. The emulator does not show this:
`tests/hwnat-stock.py` itself hands the tag with bit 15 to `hw_nat.ko`, which only
leaves it as it is.

Confirmed with the image's own system in an emulator (`tests/nat-test.sh`,
2026-12-28), without any hardware NAT:

- pppd, netifd and the firewall handle all eight ways: IPv4 and IPv6, plain, VLAN
  100, PPPoE, and both. So do two VLAN tags, and the way with one cable.
- The firewall sets the largest TCP segment to 1452 bytes (IPv6: 1432) for PPPoE. The
  hardware needs that, it does not split packets.
- UDP packets that come in fast keep their TTL in software, all but the first of a
  group. That is the kernel (fraglist GRO, `ethtool -K <port> rx-gro-list off` ends
  it), not our driver.
- When a WAN comes up, the service for encrypted DNS saves something in
  `/etc/config/dhcp`.

Read in our image: the watchdog for the hardware NAT takes a gateway that answers ARP
but no TCP, with no answer from the internet either, for a fault. After 1 to 3
minutes it switches the hardware NAT off for good and restarts the router. A home-made
provider for a test has to answer TCP, if only with a refusal.

Guesses, to be measured:

- **A WAN with an MTU below 1500 set by hand** has the same problem as PPPoE, and no
  patch for it. By reading the kernel and the driver, 2026-12-29: in software each
  packet is compared with the MTU of the way out. For the hardware nobody does that,
  and its limit is counted from the largest MTU of all sockets of the switch, so from
  1500 (patch 0037: never from more). UDP packets longer than the MTU of the WAN would go
  out as they are. For TCP the firewall sets the size. Until that is measured, such a WAN is safe only with the
  hardware NAT off.
- Fragments, and packets with IP options or IPv6 extension headers, are expected to go
  through the CPU also when their connection is in hardware.
- If the PPE writes the TOS byte of the entry into every packet, the marks for a full
  queue (ECN) are lost in hardware. Stock would have the same.
- A WAN with a typed-in MAC address far from the router's own may get no entry for
  the way back: the PPE knows our addresses by a range of two.
- A LAN bridge with VLANs of its own (VLAN filtering): a LAN socket with tags gets
  its tag like the WAN, one without tags gets none, as on MediaTek's chips. Only read.
- For the fibre: stock has a second set of limits, one per WAN (0x1fb52300 on), and
  the type field then holds the number of the fibre channel.

### Hardware NAT to WiFi

Patches 0021 to 0030 have it, off by default. The hardware NAT hands packets to the WED, a
block in the EN7523 that puts them into the rings of the WiFi chip. How, with what risks, and
the steps on the router: [wifi-offload.md](wifi-offload.md).

Confirmed on the router, 2026-12-27, in two trials with one phone on 5 GHz:

- Downloads go through the hardware at the same speed as through the CPU, 457 to 585
  Mbit/s, with 7 to 12 % CPU instead of 67 to 71 %. All checksums right.
- The small reset of the WiFi chip works, with the WED and without. The full reset works
  without the WED.
- **The full reset of the WiFi chip with the WED attached froze the router**, two times out
  of two. The cause is known in part. Since patch 0029 there is no such reset any more, the chip
  is given up instead (on the PC only, 2026-12-27).
- **Stock does not start when the WiFi chip does not answer.** Seen after the second freeze: its
  kernel ran, from bank 2, and hung in loading its WiFi driver, which comes before its Ethernet.
  The MT7916 was on the bus and its config space answered, but none of its registers. Ten starts in
  a row, four of them without a link on the cable. The tenth is recorded, that the others were
  stock too is very likely. The watchdog's restarts did not end that, cutting the power did.
- **An access to such a chip holds the CPU up**, reading and writing alike: 1.07 s each in stock,
  which has a timeout for its bus (0x1fb00060) and then reads deadbeef. Without that timeout
  probably for ever (guess). What our boot leaves in that register is not known yet, 0029 prints
  it.
- With downloads in hardware and one client a `ping` beside a download takes 45 to 46 ms. Nothing
  in our driver limits what waits in the chip. A limit is open work that needs a source we may
  use, see "The waiting time" there.

Not tried: IPv6, 2.4 GHz, several clients.

| Part | What | From |
|---|---|---|
| Two WED units, for PCIe port 0 and 1 | registers 0x1fa02000 and 0x1fa03000 (0xb00 each), WDMA 0x1fa06000 and 0x1fa06400 (0x400 each), interrupts SPI 67, 69 to 71 and 68, 72 to 74 | read in stock's device tree and driver, 2026-12-27 |
| Unit for the MT7916 | the second one, its main function is on `pcie@1fa92000` | confirmed by the PCI addresses, 2026-12-27. That the WED takes this one is read in mt76 |
| Number of a client in a hardware entry | 8 bits, so 256 clients. The BSS has 6 | read in stock's `whnat.ko` and the public driver |
| One reset line for the WDMA of both units | not used, stock does not either | what it does to the hardware NAT is unknown |

### WiFi

Confirmed on the router, 2026-12-27. Both bands sent for about 10 minutes, with
the owner's yes, a country set, WPA2/WPA3. A second device received both well. One phone
in the same room (guess) joined both and ran a speed test in its browser against a
computer on `lan1`:

| | Down, Mbit/s | Up, Mbit/s | CPU, both cores |
|---|---|---|---|
| 5 GHz, channel 36, 80 MHz | 411, 460, 411 | 499, 511, 561 | 52 to 65 % down, 75 to 85 % up |
| 2.4 GHz, channel 11, 20 MHz | 122, 130 | 69, 130 | 20 to 40 % |

- The link rate was 1200 Mbit/s on 5 GHz (HE, 2 streams) and 287 on 2.4 GHz.
  Channel 11 was busy for almost half of the time, mostly with other networks.
- **Download on 5 GHz is not held back by the CPU.** The chip mostly got 1 or 2
  packets to pack into a frame. How many fit depends on the phone: 2, 5 or 7
  packets of 1500 bytes for the three sizes a client can announce. Packing alone
  does not explain the speed: 690 to 820 Mbit/s should be possible with 2 packets
  (calculated). What does hold it back: see "Download on 5 GHz" below.
- Other networks are not the reason: channel 36 was busy for 6 % of the time with
  our access point on and nobody connected (33 seconds, 2026-12-27 09:30).
- **WPA3**: the phone joined both bands with it, in the mode WPA2/WPA3 (`auth_alg=sae` in the
  router's log for both radios). WPA3 alone was not tried.
- Without a country our image uses the world rules: 20 dBm, and no access point on
  channels 149 to 165 (tried on 149, it did not start).
- The chip's sensors showed 84 to 86 °C (limit 110 °C). During downloads to a phone on 5 GHz, with
  WiFi through the hardware switched off, it was 95 to 100 °C (2026-12-27, `wifi-offload.md`).
  mt76 asks the chip to protect itself at 120 °C (read in mt7915/mcu.c, not seen).
- The counters for retries and failed frames stay 0 on both bands: likely not
  counted by the driver. Do not use them.
- Not tried: 160 MHz, channels with radar detection, several devices, a second
  room, more than 10 minutes.

- **Stock switches its WiFi on at every start**, on both bands (seen 2026-12-27). `wifi
  down` holds until the next start only.

#### Download on 5 GHz

Measured 2026-12-27 with a WiFi 6 phone with two streams and 160 MHz, up to about 1 m from
the router (distance guessed from the signal), 80 MHz, WPA2, `curl` on the phone, a computer
on `lan1`, image with patches 0021 to 0026 and both WED switches off. Speeds from the
counters of the router, 5 seconds each. "Repeated" = frames that had to be sent again, from
`tx_mpdu_attempts` and `tx_mpdu_success` of `ethtool -S`.

| | Down, Mbit/s | Repeated |
|---|---|---|
| Two streams, as shipped, 1 or 8 connections, channels 36 and 149 | 376 to 541, once 291 while the phone was moved | mostly 23 to 36 %, lowest 14 % |
| Two streams, step fixed to MCS 7, 9, 10 (at 6 dBm) | 457, 325, 519 | 4.5, 36, 24 % |
| One stream, MCS 11, all three antennas | 321 to 454 | 1 to 5 % |
| First antenna alone, MCS 11 | 427 | 0.8 % |
| Second antenna alone, MCS 11 | 341 | 1.5 % |
| Two streams over two antennas instead of three (test module) | 491, 544 | 29, 23 % |

Up: 557 to 660 Mbit/s, routed 564, CPU 76 to 86 %.

- **Confirmed: with two streams at the top steps about a quarter to a third of the frames
  is sent again.** Each of the first two antennas alone is clean at the top step, so the
  amplifiers and the factory data are good. The third was not tried alone.
- **Confirmed: these do not change it**: beamforming off, channel 36 or 149, 29 or 6 dBm,
  the long guard interval (1.6 us), two antennas instead of three.
- **Confirmed: stock has it too, and no less.** Same day, same phone, same place, stock
  firmware (also mt76, with its own WED code):

  | Stock | Down, Mbit/s | Repeated | CPU |
  |---|---|---|---|
  | 160 MHz (its default), 1 connection | 520 | 49 % | 34 % |
  | 80 MHz, 8 connections, twice | 321, 463 | 41 % | 23 to 26 % |
  | 80 MHz, up, 1 connection | 551 | 1.5 % | 30 % |

  Measured by the phone over the whole transfer, so a little lower than a count in the
  middle of it. Stock needs about half of our CPU time for it.
- So our driver is not the reason. Guess: the place of the phone. Two streams need
  different paths through the room, and a phone that lies in sight close by has nearly the
  same one for both. Or the receiver of this phone, or the board. Not known: the same
  phone some metres away or in the next room, and another client.
- The phone announces the largest frames (11454 bytes, 7 packets). The chip still packed
  only 1 or 2. It decides that itself.
- The queue limit of the kernel (AQL): no conclusion. One pair of runs showed 321 with it
  and 418 without, the next 426 and 443. In the third round the phone kept leaving.
- The factory data has no calibration beyond the 4096 bytes (flag at 0x19a is 0), so the
  driver leaves nothing out. It says 3 antennas and 2 streams on 5 GHz.
- `iw dev ... set txpower` does nothing, `iw phy phy1 set txpower` works.
- The phone leaves a network without internet by itself, at times after 10 seconds. Look
  at the table of clients before believing a slow run.
- All three WiFi modules can be replaced while the router runs (`wifi down`, `rmmod`,
  `insmod`, `wifi up`), three times without a fault. The radio gets a new name each time.

### Setup page

All ten steps opened and the settings were applied, 2026-12-27, with every
default kept (so WiFi stayed off) and a password. No error in the browser.

The first image also tried to mount the stock firmware's UBIFS volumes
(`overlay1`, `overlay2`, `lastlog`) read-write: `block-mount` with `anon_mount` on,
which the NAS package sets. Only the read-only flash stopped it. The parent's
patch 0061 ends that, confirmed in the second image the same night.

