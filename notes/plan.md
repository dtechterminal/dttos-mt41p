# Plan

First research, 2026-12-26. The statements about other people's work come from
their own descriptions and were not tried.

## What exists already

- **OpenWrt main** has the subtarget `airoha/en7523` (Linux 6.18), marked
  source-only, with one device: Airoha's evaluation board.
- **[Kiwironic/openwrt-en7523](https://github.com/Kiwironic/openwrt-en7523)**
  ([forum thread](https://forum.openwrt.org/t/release-openwrt-port-for-en7523-ax3000-router-mt7916-2x2-ax-mt7530-switch-build-instructions-firmware-blobs/253290)):
  a port to another EN7523 + MT7916 router. It reports Ethernet, both PCIe
  ports, WiFi, NAND and the NPU working on 6.18, and fibre not included. Its
  notes on the PCIe root port BAR, the kernel load address (0x80208000) and
  the NPU driver as a module saved time. Its README gives the licences: the device tree and
  its own driver code GPL-2.0-only or BSD-2-Clause, patches the licence of the files they
  change, and the makers' firmware files, which are not in it. There is no `LICENSE` file.
  We took no code from it. Patches come from their original authors (kernel or OpenWrt
  lists), with the authorship kept.
- **[OpenWrt PR 20104](https://github.com/openwrt/openwrt/pull/20104)**
  (draft): many EN7523 devices, drivers and a draft fibre driver. **Do not copy
  its shared kernel config or default packages**: they switch on the fibre
  driver and optics, and add `xpon-agent`.
- **Ethernet**: the kernel patches for the EN7523 are no longer in that pull
  request. They are in
  [Sirherobrine23/airoha_kernel](https://github.com/Sirherobrine23/airoha_kernel),
  branch `airoha_all`. We take three of them, with their authorship.
- **Fibre on relatives**: PRs
  [24577](https://github.com/openwrt/openwrt/pull/24577) (EN7528) and
  [27122](https://github.com/openwrt/openwrt/pull/27122) (EN751221). The
  parent's own fibre driver is for the Nokia G-2425G's optics chip, not the
  EN7571 here.

## What the parent needed

Written 2026-12-27, in the parent from the commit in `parent.lock` on: `ci/build.sh` takes
the target, the endings of the image files and the image checks from `device.sh`; the phone
settings package no longer asks for the Nokia's phone driver on other routers; the updater
names its image after the target; the web UI knows the WiFi 6 widths. The other routers get
the same configuration as before.

## Steps

1. **Back up.** Read out `u-boot` and every UBI volume, record the hashes, keep
   them in `backups/`. Unpack the stock FIT and root filesystem on the PC.
2. **Close the open questions** in `board-facts.md` from the backup: WiFi
   calibration, where the MAC addresses are, signature checks in U-Boot,
   the watchdog, the stock upgrade path (`/lib/upgrade/iopsys.sh`).
3. **A way back.** Work out the bank fallback on paper and against the backup,
   including a kernel that hangs. Write it down before anything is flashed.
4. **Build a plain OpenWrt** for the board, on the PC: device tree from the
   stock one, Ethernet and WiFi patches, FIT with the configuration name U-Boot
   wants, `boot` and `rootfs` volumes. **Done 2026-12-26**, not started on the
   router: `build.sh`, `device/`.
5. **First start** in bank 1, stock staying in bank 2, as `way-back.md`
   describes. **Done 2026-12-26**, see `board-facts.md`.
6. **DTTOS**: the parent change, then `device/` and the web UI. **Done
   2026-12-27**. Settings that stay and sysupgrade: **installed 2026-12-29**. What was not
   tried with it: `way-back.md`, "An image that may write the flash", end of step 6.
7. **Hardware NAT** without the NPU: **done 2026-12-27**, on by default. IPv6, PPPoE
   and VLAN tags (patches 0032 to 0034) were measured on the router on 2026-12-29, see
   `board-facts.md`. Open: an image with patch 0037 (UDP into PPPoE), plain IPv4 and
   IPv6 between two sockets, and an MTU below 1500 set by hand.
8. **Hardware NAT to WiFi clients**: tried twice on the router on 2026-12-27, on by
   default since 2026-12-29 (the owner's decision). Downloads go through the hardware with 7 to 12 % CPU instead of 67 to 71 %,
   and the small reset of the WiFi chip works. A full reset of the chip with it froze the
   router twice, and the second time only a power cut brought stock back. Since 0029 there is
   no such reset: when the chip crashes WiFi is off until a restart, and the cables go on. 0030
   closes a moment in which an interrupt could have been left that nobody serves.
   **Open: the third trial**, which has to show that, see [wifi-offload.md](wifi-offload.md). Trial A
   in [way-back.md](way-back.md), which had to come first, passed on 2026-12-28.
   After it: does a restart without a power cut bring the chip back? Then the router can do it by
   itself. **Open too: a limit for what waits in the chip.** Nothing in our driver has one, and a
   `ping` beside a download is 45 to 46 ms with one client. It needs a source that we may use.
9. **Later**: fibre (EN7571; the steps to the internet over it are in
   `internet-over-fibre.md`), NPU (upload from WiFi without the CPU), phone port: drivers
   and a test script since 2026-12-28, not tried on the router, `phone.md`.

## Counters of a line behind the hardware NAT

Written 2027-01-02, patch 0041, not tried on the router. The EN7523's hardware NAT counts
nothing. A socket counts every frame on its wire, the kernel those of the CPU: the
difference went through the hardware. It is given to the VLAN and PPPoE devices on the
socket when all hardware flows there use the same ones. In any other case nothing is
guessed: the devices stand in `/sys/module/airoha_eth/parameters/uncounted`, 150 seconds
longer than it lasts, and the pages say "Not known":

- two VLANs on one socket, or a VLAN and untagged traffic, both in the hardware;
- a VLAN on a socket that is also in a bridge, and every bridge: the switch forwards
  between its sockets by itself.

Internet without a VLAN and without PPPoE needs none of it: the socket's counter is right.

Needs patch 0097 of the parent, so `parent.lock` has to move to a commit that has it in
the same pull request. Test on the PC: `tests/true-counters.sh <parent>`.

To prove on the router, with the owner's yes: the steps in the parent's
`notes/true-counters.md`, but with the two VLANs on two sockets that are in no bridge.
Above all whether this switch counts the 4 bytes of the checksum (a G-2425G's does). If
not, the bytes of the line are 4 per frame too few.

## The hardware NAT test on the router

Done on 2026-12-29 with one cable, all but the two cases that need the second one. The
results are in `board-facts.md`. This is how to do it again, after a change to the driver.
The computer was a Mac whose adapter drops full-size frames with a VLAN tag: `SIZE=1496`
before the command, `SIZE=1488` for a VLAN with PPPoE.

To ask the owner first:

- **Writes.** The test writes only to the router's RAM: a copy that lies over
  `/etc/config`, and switches of the driver.
- **No return by itself.** While a start is on trial, stock comes back after 10
  minutes, which was the owner's condition. The test takes longer and needs
  `boot-guard keep`. An image that may write the flash then writes the boot flags and
  stays over restarts: stock comes back only with `boot-guard stock`. One that may not
  stays until the next restart. The installed OpenWrt is no longer on trial once its
  start was good.
- **The internet** behind the router is away for 20 to 25 minutes, and what is saved in
  its web interface meanwhile is lost.
- **The computer in the LAN.** The test program is copied to `/tmp/nat-test` there and
  compiled there. Somebody types one `sudo` command and leaves it running. A Mac may
  need Apple's command line tools first (`xcode-select --install`), which stay
  installed.
- **A second cable** from that computer to lan4, for plain IPv4 and IPv6. Without it
  these two are left out. It needs a change in the network settings of the computer,
  see step 2.

Then:

1. Start the image the usual way. If it is on trial, with the owner's yes: `boot-guard keep`. The hardware
   NAT has to be on, with no unsaved changes in the web interface.
2. The first cable goes from the computer to lan1. Only for the second one: first take
   the IPv4 and IPv6 addresses away from that socket in the computer's settings, but
   leave the socket on, then plug it into lan4. Until `cases` runs, lan4 belongs to the
   LAN. The computer would probably get a second address in the same network by DHCP,
   and look for the router through the wrong cable once lan4 is the WAN. The test would
   lose the router, whose settings come back after 8 minutes. This is reasoned, not
   tried.
3. `tools/nat-test.sh start`, with the second cable `WAN_IF=<that socket>` before it. Then
   the `sudo` command that it prints, on the computer.
4. `tools/nat-test.sh cases`, about 8 minutes. If a case is wrong, look at the printed
   entry and the first wrong frame. IPv6 is the likeliest one.
5. `tools/nat-test.sh limits`, about 12 minutes. The line "limits before the
   test" has the value of the register that may drop long frames (`drop`): it belongs into
   `board-facts.md`. Then it says for each limit if longer packets go to the CPU or are
   dropped. On 2026-12-29: only number 1 counts, and they go to the CPU.
6. `tools/nat-test.sh stop`. It also ends the program on the computer. The router's
   settings come back by themselves too, after 8 minutes without contact or with a
   restart. Pull the second cable, then put the settings of that socket back.
7. **Back to stock**, unless the owner wants OpenWrt to go on running: `boot-guard
   stock`. That restarts the router, so ask before. Then look if stock is up.

## Known and left for later

Found while reviewing the kernel patches, 2026-12-26. None of it matters for a
first start.

- **USB**: the controller starts (patch 0012, 2026-12-27). Try a stick in the
  socket, then a phone.
- **Spanning tree, 802.1X, LLDP**: the switch driver did not send such frames
  to the CPU on the EN7523. Patch 0010 does what the stock firmware does. Not
  tried on the router. With it, a WAN on two LAN ports at once still needs a
  typed-in address for the second one: both ports carry the same address.
- **Kernel size**: `boot1` has room for 3,682,304 bytes, the image of 2026-12-27
  leaves about 57 KB. sysupgrade refuses a larger one. It could make the volume larger
  from stock, by name, but there is no code for that.
- **Upgrade cut short while the settings go over**: they are lost then, the
  firmware is not. Between emptying `rootfs_data` and filling it is about a
  second. So save a backup of them first.
- **The firmware page** is the parent's, and has no words for a flash with a fault. What
  it would have to show: "What the web page cannot say yet" in `way-back.md`. The router's
  part already sends it.
- **sysupgrade says "Failed to create the configuration backup"**: in the minute
  after a schedule was changed, also after a first start. It lists a file that the
  scheduler then takes away. Nothing was changed, try again. Seen once on the
  virtual router, 2026-12-27.
