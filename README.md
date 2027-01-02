# DTTOS for the GX Group MT41P

DTTOS (OpenWrt with the Cortex web UI) for the GX Group MT41P fibre router, sold as
"Moksha T41 PRO". Its stock firmware is GX's MayaOS.

**Experimental. It runs on one router, the author's, since 2026-12-29.** There it stays over
restarts, keeps its settings, and has worked with a cable and with WiFi. **Fibre and phone do
not work.** So the Internet has to come from another box. "Works" below was seen with one of the
images of these days. What was seen with exactly the files of the release is at the top of
[its page](https://github.com/dtechterminal/dttos-mt41p/releases).

The stock firmware stays in the second bank of the flash. A start that does not work out brings it
back by itself, and after three crashes in a row the next restart does. That covers most faults
and not all, and stock then has no WiFi until you switch it on again. There is no way back over a
serial cable. So read [Install](#install) to its end before you begin, and do not use a router
that you need.

| | State | |
|---|---|---|
| LAN, web UI | works | sockets 1 and 4. The other two: not tried |
| NAT | works | 920 Mbit/s in software, 936 in hardware without load on the CPU (the default). One connection, one socket. With a VLAN tag, PPPoE and both, IPv4 and IPv6: 930 Mbit/s in hardware each way (2026-12-29); in v2026.12.1 UDP uploads into PPPoE stay with the CPU, 317 to 527. Switch hardware NAT off for an MTU that is set below 1500 by hand |
| Heat | it runs warm | CPU 71 °C idle. WiFi chip 84 to 86 °C with both bands sending, 95 to 100 °C during fast downloads on 5 GHz (critical from 110 °C). The driver asks the WiFi chip to protect itself at 120 °C (read in its code, never seen). Nothing slows the CPU down or switches it off |
| WiFi | works | one phone about 1 m away: 5 GHz 290 to 540 Mbit/s down, 450 to 720 up, 2.4 GHz 120 to 130 down, 70 to 130 up. Two days as an access point with seven devices, up to six at once, without a fault (2026-12-29 to 31) |
| Keeping settings, upgrades | works | ten restarts, three crashes, upgrades with and without settings (2026-12-29). A start and an upgrade cut off by a hard reset ended in stock. With a power cut in their place: on a PC only, see the [end of step 6](notes/way-back.md#an-image-that-may-write-the-flash) |
| Internet on a LAN socket | tried on a PC only | |
| USB | starts | no device plugged in yet |
| Fibre | does not work | the receiver ran for 24 minutes without a fibre and without a freeze. Nothing was received yet: [fibre](notes/fibre.md) |
| Phone | does not work | drivers and a test script are written, tried on a PC only: [phone](notes/phone.md) |

| | |
|---|---|
| Chip | Airoha/EcoNet EN7523, two Cortex-A53 cores run as 32-bit ARM |
| Memory, flash | 512 MB RAM, 512 MB SPI NAND |
| WiFi | MediaTek MT7916, 2.4 and 5 GHz |
| Ports | 4 LAN, fibre, phone, USB |

- [The features of the other DTTOS routers, and their state here](notes/parity.md)
- [What we know about the board](notes/board-facts.md)
- [The way back to the stock firmware](notes/way-back.md)
- [WiFi through the hardware](notes/wifi-offload.md): on by default in images after v2026.12.1, still a trial. Off in that release.
  Downloads worked in two tries, but a full reset of the WiFi chip with it froze the router.
  There is no such reset any more, and that has not been tried on the router yet
- [The plan](notes/plan.md)
- [What is needed for internet over the fibre](notes/internet-over-fibre.md): a
  study. Of it only the receiver has run, without a fibre

"The owner" in the notes and tools is whoever the router belongs to. For your router that is you.

## Install

**Read this to the end before you begin.** What says "done" below was done on one router,
the author's, partly with earlier images. What says "tried on a PC only" was never done on a
router. We know of nobody else who has done any of it.

You need:

- an MT41P whose stock firmware runs **from bank 2** (step 3 looks), and SSH as root on it. How to
  get that login is not described here;
- a Linux PC with a cable to a LAN socket, and on it `ssh`, `scp`, `git`, `dtc`, `fdtget`,
  `fdtput`, `xz`, `unsquashfs`, and Python 3 with the module `unicorn`. On Debian and Ubuntu the
  packages should be `device-tree-compiler`, `xz-utils`, `squashfs-tools` and `python3-unicorn`
  (not tried). For a login with a password also `sshpass`. The tools do not run on a Mac. Windows
  was not tried;
- a phone that knows the router's WiFi, for step 6;
- about an hour, and your hand near the power plug.

**When something is not as written here, stop.** Up to step 5 nothing is written to the router.

### 1. The tools and the files

Take the tools from the same release as the files:

```
git clone -b v2027.1.1 https://github.com/dtechterminal/dttos-mt41p
cd dttos-mt41p
mkdir images
```

Put the files of the [release](https://github.com/dtechterminal/dttos-mt41p/releases) into
`images`, all but the big one with the sources. Then:

```
(cd images && sha256sum -c SHA256SUMS)
for p in ssh scp dtc fdtget fdtput xz unsquashfs; do command -v $p >/dev/null || echo "missing: $p"; done
python3 -c 'import unicorn'
```

The last two lines have to say nothing. Install what is missing now: if your Internet comes through
this router, there is none from step 5 on.

All later commands run in this folder, in one shell.

### 2. A login for the tools

They call `backups/router/r '<command>'`. Git leaves `backups/` alone. Put in the address of your
stock firmware. As shipped that is 192.168.201.1. DTTOS has another one, see step 9:

```
mkdir -p backups/router && chmod 700 backups
cat >backups/router/r <<'EOF'
#!/bin/sh
STOCK=192.168.201.1
exec ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "root@$STOCK" "$1"
EOF
chmod +x backups/router/r
timeout 10 backups/router/r 'cat /proc/uptime' </dev/null
```

**The last line has to answer by itself, without asking you for anything.** Later steps call the
router in a loop, also the one that is the only way out when stock does not start, and there
nobody can type a password. If yours has one, put it into a file. Run this line alone, type the
password and press Enter. Nothing is shown:

```
(umask 077; read -rs p && printf '%s\n' "$p" >backups/router/password)
```

Then put `sshpass` in front of `ssh`, and try again:

```
sed -i 's|^exec ssh |exec sshpass -f "${0%/*}/password" ssh |' backups/router/r
timeout 10 backups/router/r 'cat /proc/uptime' </dev/null
```

This login is for the stock firmware. DTTOS refuses it once it has a password of its own.

This does not check who answers, so use it over the direct cable only.
*(The author has another login command. Both of these were tried on a PC only.)*

### 3. Is it the same router? Only reads

```
R=backups/router/r
$R 'fw_printenv -n boardid; fw_printenv -n hardware_version
{ fw_printenv -n bootcmd; fw_printenv -n fallback_check; } | tr -d " \001\n;" | sha256sum | cut -c1-16
fw_printenv active_image new_image boot_try boot_try_max
grep DISTRIB_DESCRIPTION /etc/openwrt_release
dmesg | grep "spi-nand spi0.0"'
```

It has to say:

- `en7523-sutlej-mt41p`, then `1.0`, then `76ad82f8be809f12`. The last one is the sum of the boot
  loader's script that picks the bank. With another one nobody knows the way back;
- `active_image=2`, `new_image=2` or `-1`, `boot_try=-1`, `boot_try_max=-1`. **With
  `active_image=1` your stock runs from the bank that would be overwritten: do not go on**;
- `MT41P_V2.5` in the line `DISTRIB_DESCRIPTION`. Another version of the stock firmware was never
  tried: with one, open an [issue](https://github.com/dtechterminal/dttos-mt41p/issues) before you
  go on;
- an Etron flash chip with 512 MiB. The lines can be missing when the router has run for long.

*(The first three lines were compared with the author's backup, on a PC.)*

### 4. A complete backup. Only reads

```
D=backups/flash-$(date +%F)
mkdir -p "$D"; chmod 700 "$D"
$R 'cat /dev/mtd0ro' >"$D/mtd0-uboot.bin"
for n in 0 1 2 3 4 5 6 7 8 9 10; do
	$R "cat /dev/ubi0_$n" >"$D/ubi0_$n-$($R "cat /sys/class/ubi/ubi0_$n/name").bin"
done
$R 'sha256sum /dev/mtd0ro /dev/ubi0_[0-9] /dev/ubi0_10' >"$D/router.txt"
(cd "$D" && sha256sum mtd0-uboot.bin ubi0_?-*.bin ubi0_10-*.bin) | paste - "$D/router.txt" |
	awk '{ print ($1 == $3 ? "same      " : "DIFFERENT ") $2 }'
ls -l "$D"
```

There have to be 12 `.bin` files, about 105 MB together, and 12 times `same`. `overlay2` and `lastlog`
can differ, because stock writes there while it runs (a guess: on the author's router all were the
same). When another one differs, read it again.

Copy the folder to a second place. It holds passwords, serial numbers and your router's own
calibration: **never publish it**, and nobody else's can replace it. The names matter: the tools
look for `backups/flash-*/mtd0-uboot.bin`.

*(The author's backup was made with `nanddump` and `dd`. This loop was tried with a made-up
router only. Writing bank 1 back from a backup was never tried.)*

### 5. Cables

Take the fibre out and put the caps on both ends. It stays out whenever DTTOS runs or starts, also
during restarts: only software holds the laser off, and nobody has measured whether that is enough.
Leave only your PC connected.

### 6. The way back first: stock without its WiFi driver

**Writes one variable of the boot loader and restarts stock.** Every way back from DTTOS is such
a start, so it has to be seen once before anything else is written.

**Do steps 0 to 5 of [Trial A](notes/way-back.md#trial-a-stock-with-extra-before-any-other-try).**
They say what has to be seen at each point. The heart of it are three calls. The first only looks.
The second writes, and restarts stock. The third, two minutes later, has to say `Stock runs without
its WiFi driver, as it was told to.`

```
tools/stock-wifi.sh
tools/stock-wifi.sh off
```

Wait two minutes, then:

```
tools/stock-wifi.sh
```

When it says `NOT restarted. First keep the log`, do what it says and look into Trial A.

**The risk:** if stock does not come up with this variable at all, a power cut alone does not help.
Read step 3 of Trial A before you begin: it has the only way out.
To undo this step: `tools/stock-wifi.sh on --chip-was-fine`.

*(Trial A: passed on 2026-12-28. Switching the driver on again: not noted as done.)*

### 7. A place for the settings

**Writes**: adds the volume `rootfs_data` (128 MiB) out of free space. Once per router.

```
tools/make-settings-volume.sh
```

It has to end with `Done. The other volumes are as before.` Without this volume DTTOS runs, but
forgets its settings. When it says `STOP`, your volumes are not like the author's: do not make the
volume by hand, and open an [issue](https://github.com/dtechterminal/dttos-mt41p/issues) with the
names and sizes that it shows.

*(Done in the night of 2026-12-28 to 29.)*

### 8. Write DTTOS and start it

**Writes bank 1 and the boot flags, and restarts the router.** The stock firmware in bank 1, if
there is one, is gone then.

```
I=images/openwrt-airoha-en7523-gxgroup_mt41p-squashfs
WRITABLE=flags KERNEL_CONFIG=images/kernel.config \
	tools/try-image.sh $I-boot.itb $I-rootfs.squashfs
```

- First it checks the image, starts it on your PC with the boot loader from your backup, and looks
  at the router. When it says `STOP`, look at the reason and do not work around it.
- It writes both volumes, reads them back (`reads back the same`, twice), sets the flags and
  restarts. When it stops after it has begun to write, bank 1 is not usable, but the flags still
  say stock: the next start is stock.
- **When the last line says `NOT known that they are right again`, do not restart and do not pull
  the plug**: "If anything differs" in
  [the way back](notes/way-back.md#writing-openwrt-to-bank-1).
- After the restart nobody watches, and the script ends. To see the restart, name a second
  computer on the router's LAN with `WATCH_FROM=user@host`. It has to take an SSH key.
- If the plug was pulled after step 6, the script asks for the word
  `--stock-was-seen-with-extra`. Give it only when step 6 has passed on this router.

*(Done with this tool. DTTOS is installed since 2026-12-29.)*

### 9. The first start

**Leave the PC connected and the plug in.** The router has ten minutes to show that it can be
reached. It needs an answer from a device on the LAN, else stock comes back.

DTTOS is at 192.168.1.254, not at the address of stock. Your PC gets a new address from it, in the
same network. **If you gave the PC a fixed address (192.168.201.x), change that to "automatic" or to
192.168.1.x now**: with the old one nobody answers the router, and stock comes back after the ten
minutes. After about two minutes:

```
ssh-keygen -R 192.168.1.254
ssh root@192.168.1.254 boot-guard status
```

There is no password yet. SSH asks about a new host key: that is right here, it is another system.
Repeat the last line until it says `OpenWrt works and stays. If a start fails, stock comes back.`
On the author's router that took 103 seconds. Do not use `boot-guard keep` before that: it ends
the check.

Then open http://192.168.1.254. The browser goes on to https and warns, because the router has made
its certificate itself: over the direct cable that is expected, go on. Set a password, and switch
WiFi on in the setup page.

- **Internet**: choose the LAN socket in the setup page and press "Apply settings" first. Only then
  plug in the cable of the other box:
  [the order](notes/parity.md#the-cable-of-the-providers-box). **Take that cable out before every
  restart, and when nobody is near**: in stock the socket belongs to the LAN, and stock would give
  out addresses in the other box's network. *(Tried on a PC only.)*
  The other box may use 192.168.1.x itself: the LAN comes first then, and both work. Only when that box
  has the very address 192.168.1.254 there is no Internet: give the router's LAN another network, such
  as 192.168.2.254, in Settings, Networks. *(Tried on a PC only.)*
- **An MTU below 1500 that you set by hand** (not PPPoE, that is fine): switch hardware NAT off, in the setup page under
  "Performance", or later in Settings, Internet, Advanced, Flow Offloading: "Software", "Save", then
  "Save & Apply". The setup page says that this takes effect at the next restart. So restart once
  after "Apply settings", wait for `works and stays`, and only then plug in the cable of the other
  box. *(Never tried on the router.)*
- **What the router asks other servers**, and where to switch it off:
  [below](#what-goes-to-other-servers).
- **A setting is gone after a restart**: ask `boot-guard status` over SSH. After a fault of the flash
  nothing is saved until the next restart, and the web page does not say so yet.
- **You have locked yourself out**, for example with a firewall rule: stock does not come back by
  itself then. See "Settings that lock OpenWrt out" in
  [the way back](notes/way-back.md#an-image-that-may-write-the-flash). *(Tried on a PC only.)*
- **Nothing answers for five minutes**: pull the plug, wait half a minute, plug it in again.
- **Stock is back**: nothing is lost. It has no WiFi, see step 11.

*(Done afterwards: ten restarts, three crashes on purpose, going to stock and back.)*

### 10. Upgrade

Save the settings on your PC first: a power cut in a short moment of the upgrade loses them. Keep
the fibre out and a PC on the LAN. **Take the cable of the other box out of its LAN socket**, and put
it back when `boot-guard status` says that OpenWrt works and stays. **Do not pull the power cable
before that**. The new version is on trial like at the first start.

If the power does go during the upgrade, stock should come up: on the router it did after a hard
reset in the middle of one, on a PC after a power cut, too. OpenWrt is then half written, and until it
is whole again stock's program for the fibre does not start, so do not count on stock's fibre. Install
OpenWrt again with step 8. If the script stops because the start before "did NOT end by a restart", pull the
plug, wait half a minute, plug it in again, and run the script once more.

```
ssh root@192.168.1.254 'sysupgrade -b /tmp/settings.tgz'
scp -O root@192.168.1.254:/tmp/settings.tgz backups/
scp -O images/openwrt-airoha-en7523-gxgroup_mt41p-squashfs-sysupgrade.bin root@192.168.1.254:/tmp/up.bin
ssh root@192.168.1.254 'sysupgrade /tmp/up.bin'
```

`sysupgrade -n` does not keep the settings. The router is at 192.168.1.254 then.

**The address stays when the settings are kept.** Up to v2027.1.2 a new router was at 192.168.201.1. If yours
still is, or if you gave it an address of your own, put that one into the four lines above. Only a first
install and a factory reset give 192.168.1.254. Failsafe mode always answers there.

The web UI offers a newer release, too. Releases from v2027.1.1 on are signed, the older ones are
not: the web UI warns about those, and never installs them by itself. *(`sysupgrade` on the command line: done, with and without the settings.
From the web UI: on a PC only.)*

### 11. Back to the stock firmware

First take the cable of the other box out of its LAN socket: in stock that socket is part of the LAN.

```
ssh root@192.168.1.254 boot-guard stock
```

It reads all of bank 2 first and refuses when that is damaged. Stock is at 192.168.201.1 again, so the PC
gets another address, too. Stock comes up without WiFi. To bring
WiFi back, pull the plug for half a minute, wait until stock runs, then:

```
tools/stock-wifi.sh on
```

Do this before a factory reset or an upgrade of the stock firmware. Put the fibre back only when
stock has been up for two minutes: at its start stock lets the laser's pin go for a moment. Sometimes
stock's program for the fibre does not come up, why: "Fibre at the time" in
[the board facts](notes/board-facts.md#fibre-at-the-time).

To start DTTOS again without writing it: **take the fibre out first**, then "Choosing OpenWrt by hand
in stock" in [the way back](notes/way-back.md#an-image-that-may-write-the-flash).

*(`boot-guard stock`: done several times. `tools/stock-wifi.sh on` after an install: not noted as
done.)*

### Never

- write `u-boot` (mtd0), `art`, `boarddata`, `boot2` or `rootfs2`;
- set one of the boot flags alone, or `boot_try=-1` together with `active_image=1`;
- give one of these files to the upgrade page of the stock firmware;
- use files or install steps of another router, also not of another EN7523 board. OpenWrt's usual
  steps can format the whole flash: both banks, `art` and the boot loader's settings;
- put the fibre in while DTTOS runs, or before it starts.

## What goes to other servers

All of these are on when you install:

| What | Who is asked | Off |
|---|---|---|
| **Encrypted DNS**: the names that all your devices look up | Cloudflare and Google, instead of your provider | Settings, CyberSecure, "Encrypted DNS" |
| **Device icons**: pictures of your devices | the router gets Ubiquiti's list of devices once a day, your browser the pictures from `static.ui.com`. So Ubiquiti sees your Internet address | Settings, Management, Advanced: untick "Show product pictures of clients" |
| **ISP lookup**: name and logo of your provider | `speed.cloudflare.com`, once a day and when the connection changes. The logo comes from `static.ui.com` | the same place: untick "Show the name and logo of your Internet provider" |
| **Internet latency**: the figures on the dashboard | `google.com`, `microsoft.com` and `cloudflare.com`, every minute | Settings, Internet, Advanced, "Internet Latency" |
| **Clock** | the time servers of `openwrt.pool.ntp.org` | Settings, Management: "Network Time Protocol (NTP)" |
| **Updates**: is there a new release? | GitHub, once a day. Nothing is installed by itself | Settings, Updates: untick "Check for new releases every day", then "Apply Changes" |
| **Health line** on the dashboard | `1.1.1.1` (Cloudflare), five pings once an hour | Settings, Management, Scheduled Tasks: delete the line with `cortex-health` |

A speed test runs only when you start or schedule one. What you switch on yourself, such as ad
blocking or dynamic DNS, asks more servers.

## How this repository works

The shared parts (packages, web UI version, build) are in the parent,
[DTTOS-wrt-main](https://github.com/dtechterminal/DTTOS-wrt-main). This
repository holds only what is different on this router. `parent.lock` names
the parent commit it goes with.

    ./build.sh prepare build bundle     # the images end up in dist/

The other DTTOS routers have an EN7528 chip (MIPS). This one is ARM, on another
OpenWrt target. The parent can build for it at the commit in `parent.lock`, which is on
its branch `feat/airoha-en7523`.

`device/check-image.sh` looks into a finished image and refuses it when the
laser is not held off, when anything but its own bank, its settings and the boot flags
could be written, or when U-Boot would not take it. The build runs it.
`tests/check-image.sh` breaks a good image in many ways and expects each to be refused.
`tests/first-boot.sh` runs the first start's settings with the image's own programs on the PC.

`tests/uboot-start.py` starts an image with the router's own U-Boot in an
emulator and shows what U-Boot says about it: on the router a refused image only
shows as a restart. It needs the U-Boot from a backup. `tools/try-image.sh` runs
both checks, writes an image to bank 1 and starts it. An image that can write the boot
flags stays when it runs well (`WRITABLE=flags`), any other one runs once.
`tests/try-image.sh` tries the tool on a made-up router. It writes nothing until Trial A in
[the way back](notes/way-back.md) has passed.

For an image that may write the flash:
`tests/bank-model.sh` lets every step of an upgrade and of a start go wrong and
expects stock to stay within reach. `tests/flash-vm.py` runs a built image on a
virtual router with a made-up flash chip, pulls its plug, and has the driver
write or read wrong pages, a few hundred times at random. Then the router's own
U-Boot has to start from what is left. It has to pass on exactly the image that
goes on the router. It also compares what the firmware page of the web UI says with what
then happens. `tests/settings-hook.sh` tries the mounting of the settings.
`tools/write-test.sh` shows on the router whether our driver writes the chip
right, and whether bank 2, the calibration and U-Boot stayed the same.
`tools/make-settings-volume.sh` makes the volume for the settings, once;
`tests/make-settings-volume.sh` tries it on a made-up router.

`tests/lan.sh` runs an image's first boot on the PC as far as the LAN goes and
checks the addresses of the LAN and of a WAN on a LAN port. For the WAN it needs
netifd built for the PC (`tests/build-netifd.sh`). `tests/switch.sh` runs the
switch driver's code for multicast groups and spanning tree frames.
`tests/hwnat.sh` runs the service for the hardware NAT through hangs, crashes and
power cuts, `tests/wed.sh` does the same for hardware NAT to WiFi
(`notes/wifi-offload.md` says what of it has run on the router).
`tests/hwnat-ppe/run.sh` tests the driver's table in the kernel's own test
runner, also against the entries of the stock firmware for VLAN tags, PPPoE and IPv6.
`tests/hwnat-stock.py` makes that list: it runs stock's hw_nat.ko in an emulator and
needs the flash backup. `tests/wed-stations/run.sh` runs the WiFi driver's code for clients that
come, go and move against a made-up chip: case by case, by chance, and with a
second thread in between. `tests/wed-driver/run.sh` runs the WED driver against
made-up registers, and the resets of the chip with the WiFi driver's own code.
`tests/wed-vm.sh` starts the image's own kernel and system in an emulator: an interrupt
that nobody serves, how to switch it off, and what the service does when the WiFi chip is lost.
`tools/cpu-time.sh` shows how much time interrupts take on the router, `tests/cpu-time.sh`
is its test.
`tools/pse-regs` is a module that prints three registers, not part of the image.

`tools/nat-test.sh` measures the hardware NAT on the router for the ways that
providers use: IPv4 and IPv6, with a VLAN tag, with PPPoE, with both. A small program
on the computer in the LAN plays the provider and checks every packet. It writes only
to the router's RAM. `tests/nat-test.sh` tries it with the image's own system in an
emulator, without hardware NAT. Without arguments it tries only the parts that need no
emulator.

`tests/soc-stock.py` runs our code for the CPU temperature and the random
generator next to stock's machine code in an emulator and compares. It needs the
flash backup and the built kernel tree.

`tools/release-sources.sh` packs the source archives that an image was built from into one file, to
go next to it in the release. `tests/release-sources.sh` is its test. `device/device.sh` runs it for every
release. The workflow `release` builds one on GitHub, a test build, when somebody starts it by hand.
`device/pictures/make.sh` makes the pictures that the web UI shows here.

`tools/stock-wifi.sh` keeps the stock firmware from loading its WiFi driver, or lets
it load it again, and says when the power has to be cut first. Why that is needed:
[the way back](notes/way-back.md). `tests/stock-wifi.sh` tries it on a made-up router.

### Fibre and phone

**For developers, with somebody at the power plug. Nothing here makes the fibre or the phone
work.** Read [fibre](notes/fibre.md) and [the phone socket](notes/phone.md) first: they say what
each step can break.

`tools/fibre-rx/build.sh` builds the modules that listen to the fibre, `tools/fibre-rx.sh` leads
through the steps on the router. `tests/onu-stock.py` lets stock's fibre drivers go through a
made-up registration in an emulator and compares what they write with a list. It needs the flash
backup.

`tools/phone/build.sh` builds the test modules for the phone socket, `tools/phone.sh` leads
through the steps on the router. `tests/phone-stock.py` compares them with stock's machine
code, `tests/phone.sh` and `tests/phone-vm.sh` try the script.

The commit in `parent.lock` has what these modules need.

## Licence and credits

GPL-2.0, see [LICENSE](LICENSE). A file that names another licence has that one, and a patch has
the licence of the files it changes. That goes for our own patches, too: the ones for the WiFi
driver mt76 (109 and 111 to 119, 110 is not ours) are BSD-3-Clause-Clear. The firmware of the WiFi
chip in the image is MediaTek's, unchanged from mt76, and not open source.

The port rests on the work of

- Matheus Sampaio Queiroga: Ethernet, the switch, the entries for hardware NAT to WiFi, the WED
  driver,
- Benjamin Larsson: Ethernet, hardware NAT without the NPU,
- Navid Ghahremani: IPv6 addresses in the entries for the hardware NAT,
- Ifran Ali: stopping the hardware NAT before its table is freed,
- idiazraz: flow control of mt76 with the WED,
- Caleb James DeLisle: the speed of the PCIe links,
- Felix Fietkau: MediaTek's WED driver, on which the one for this chip is based,
- [Kiwironic](https://github.com/Kiwironic/openwrt-en7523): notes on the PCIe root port and the
  load address of the kernel. No code was taken,
- and everybody who works on OpenWrt, Linux and mt76.

DTTOS is based on OpenWrt. It is not an official OpenWrt build: please report faults
[here](https://github.com/dtechterminal/dttos-mt41p/issues) and not to OpenWrt. OpenWrt is a
registered trademark of Software Freedom Conservancy. UniFi and Ubiquiti are trademarks of Ubiquiti
Inc. GX, Moksha, MayaOS, Nokia, MediaTek, Airoha and all other names belong to their owners. They
are used here only to say what is meant. DTTOS is not affiliated with or endorsed by OpenWrt,
Software Freedom Conservancy, GX Group, Ubiquiti or any of the others.
