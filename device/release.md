> **Before you install**
>
> - **Experimental, and tried on one single router**: a GX Group MT41P ("Moksha T41 PRO", hardware 1.0) with the stock firmware MayaOS `MT41P_V2.5`. Do not install it on a router that you need. Another hardware version can have other parts inside: the [install steps](https://github.com/dtechterminal/dttos-mt41p/blob/v2027.1.1/README.md#install) show how to compare yours.
> - **It runs warm**: on that router the CPU had 71 °C idle, the WiFi chip 84 to 86 °C with both bands sending and 95 to 100 °C during fast downloads on 5 GHz. That one counts as critical from 110 °C, and the driver asks it to protect itself at 120 °C (read in the code, never seen). Nothing slows the CPU down or switches it off. Leave the router in the open. In two days as a WiFi access point the CPU had 68 to 72 °C.
> - **Neither these files nor any build of this source has run on a router yet.** What is measured below was measured with the earlier releases. Since v2026.12.2 the web UI, the button scripts and the base of OpenWrt are newer, and the kernel is a new build of the same version. This build was checked on a PC only, without an emulated router: its files, the hardware NAT driver, the upgrade steps in a model with power cuts. An emulated router ran two builds from shortly before it, without a fault: one through starts, upgrades and power cuts, NAT and the LAN, the other through the first start. If you want what has run longest, take [v2026.12.2](https://github.com/dtechterminal/dttos-mt41p/releases/tag/v2026.12.2): a build of its source ran for two days as a WiFi access point, with seven devices.
> - **The fibre and the phone socket do not work.** Take the fibre out, put the caps on, and leave it out whenever DTTOS runs or starts, also during restarts. Software holds the laser off, and nobody has measured whether that is enough.
> - So the Internet has to come from another box, over a LAN socket. That was tried on a PC only.
> - **You need a root shell (SSH) on the stock firmware, a complete backup of the flash, and a Linux PC** on a LAN cable. How to get the shell is not described here. Do not begin without the backup: nobody else's can replace yours, it holds your router's own calibration.
> - **There is no way back over a serial cable.** The boot loader takes no key. If both firmware banks or the boot loader are damaged, we know of no way to save the router.
> - **Your stock firmware has to run from bank 2.** DTTOS overwrites bank 1. If yours runs from bank 1 the tools stop, and nobody has tried a way around that.
> - **There is no one-line installer.** `install.sh` installs nothing. Never give any of these files to the upgrade page of the stock firmware.
> - **WiFi is off at the first start. Keep a computer connected to a LAN socket**: when no device on the LAN answers within 10 minutes, the router goes back to the stock firmware. The address is http://192.168.201.1. There is no password until the setup page sets one, so connect nothing else before that.

### Going back to the stock firmware

It stays in bank 2, and DTTOS does not write there.

- **By hand**: `boot-guard stock` over SSH. First take the cable of the box with the Internet out of its LAN socket: stock uses that socket for its LAN and gives out addresses there.
- **By itself**: when the boot loader refuses the image, when the kernel hangs or crashes at the start, when the system hangs, and when nobody can reach the router at its first start. Seen on the one router, partly with earlier images: a refused image, a test program that hangs in place of the kernel, a forced crash, a hung system, and a start that nobody confirmed. With an image that stays, the first start that nobody can reach was tried on a PC only. After three crashes in a row the restart after them leads to stock: seen there, too.
- **When a start is cut off in its first minute or so**, stock comes up. Seen on the router with a hard reset in place of the power cut, on a PC with the power cut, too.
- **Not by itself**:
  - when the WiFi chip has frozen. If nothing answers for five minutes, pull the plug, wait half a minute, plug it in again;
  - when your own settings lock you out, for example with a firewall rule. What to do then: "Settings that lock OpenWrt out" in [the way back](https://github.com/dtechterminal/dttos-mt41p/blob/v2027.1.1/notes/way-back.md#an-image-that-may-write-the-flash), tried on a PC only;
  - when bank 2 is damaged. Then do not restart, and read [the way back](https://github.com/dtechterminal/dttos-mt41p/blob/v2027.1.1/notes/way-back.md) first.
- **The stock firmware then has no WiFi.** The install sets the boot loader's variable `extra`, which keeps stock's WiFi driver out: that driver hangs when the WiFi chip has failed. To bring WiFi back, pull the plug for half a minute, then run `tools/stock-wifi.sh on` from the repository. Do that before a factory reset or an upgrade of the stock firmware.

### What works, and what does not

| | |
|---|---|
| Seen on the one router, with earlier releases | web UI and setup page, LAN sockets 1 and 4 at 1 Gbit/s, two days as an access point, NAT with IPv4, IPv6, a VLAN tag and PPPoE (against a test program, not a real provider), WiFi on both bands, settings that stay, upgrades from the command line |
| On a PC only | Internet on a LAN socket, guest network, USB disk, VPN (WireGuard), ad blocking, the upgrade from the web UI |
| Never tried | LAN sockets 2 and 3, the WPS and WiFi buttons, PPPoE passthrough, USB with a device, port forwarding, firewall policies, blocking a device. With hardware NAT on, the open connections of a blocked device may go on |
| Wrong | the usage per device: too low while hardware NAT is on |
| Settings | after a fault of the flash nothing is saved until the next restart, and only `boot-guard status` over SSH says so |
| **Take care** | an MTU below 1500 that you set by hand for your provider: switch **hardware NAT** off in the setup page, under "Performance". It is on by default. The switch takes effect at the next restart. PPPoE is fine, its 1492 is taken care of. For UDP uploads into PPPoE the hardware is new since v2026.12.2: its settings were measured by hand on the router, the finished build was not |
| **Take care** | WiFi through the hardware (WED) is on by default, also after an upgrade from v2026.12.1. Downloads take far less CPU with it. Two days with it went without a fault, but what happens when the WiFi chip crashes was not tried since the last repair. When the WiFi chip crashes, WiFi stays off until a restart. The router itself may stop, too: then pull the plug for half a minute. After a hang it starts without WED. To switch it off: `echo off >/etc/mt41p-wed; echo off >/etc/mt41p-wed-flows` over SSH, then restart |
| **Take care** | the **WPS button** works now: after a press any device nearby can join for two minutes without the password, on networks with WPA2 or WPA2/WPA3. Who can touch the router can do that. Before, the button did nothing. Not tried on the router |
| Does not work | fibre, phone, bridge mode |

The whole list: [features and their state](https://github.com/dtechterminal/dttos-mt41p/blob/v2027.1.1/notes/parity.md).

### Which file is for what

| File | For |
|---|---|
| `...-squashfs-boot.itb` | first install: the kernel, for bank 1 |
| `...-squashfs-rootfs.squashfs` | first install: the system, for bank 1 |
| `kernel.config` | first install: `tools/try-image.sh` checks the image with it |
| `...-squashfs-sysupgrade.bin` | upgrade, **only** on an MT41P that already runs DTTOS |
| `install.sh` | names the release for the updater. It installs nothing |
| `LICENSE.mediatek-firmware` | the licence of the WiFi chip's firmware in the image |
| `SHA256SUMS` | check sums of the files above. Compare them before you begin |
| `SHA256SUMS.sig` | the signature of `SHA256SUMS` (Ed25519 and ML-DSA-65). The updater on the router checks it |
| `...-sources.tar` | the source archives that the build has downloaded. Not needed for the install |

**First install:** the [steps in the README](https://github.com/dtechterminal/dttos-mt41p/blob/v2027.1.1/README.md#install), all of them, in that order.

**Upgrade:** save a backup of the settings on your PC, take the cable of the box with the Internet out, keep a computer on the LAN, then use `sysupgrade` with the `sysupgrade.bin` file ([step 10](https://github.com/dtechterminal/dttos-mt41p/blob/v2027.1.1/README.md#10-upgrade)). The web UI offers a newer release, too, but that way was tried on a PC only. This release is signed: the router checks the signature, in the file `SHA256SUMS.sig`. It installs a release by itself only when you have switched that on, it is off at first. Do not pull the plug meanwhile. If the power does go, stock should come up: on the router it did after a hard reset in the middle of the upgrade, on a PC after a power cut at each of many moments. Then install again from stock: until that is done, stock's program for the fibre does not start.

### Source, licences and names

This is a modified build based on OpenWrt. **It is not an official OpenWrt build.** Please report faults [in this repository](https://github.com/dtechterminal/dttos-mt41p/issues), not to OpenWrt.

The source of these files is in the archive `...-sources.tar` (what the build has downloaded) and in

- [this repository](https://github.com/dtechterminal/dttos-mt41p) at the tag of this release,
- [DTTOS-wrt-main](https://github.com/dtechterminal/DTTOS-wrt-main) at the commit in the file `parent.lock` of that tag (branch `main`),
- [OpenWrt](https://github.com/openwrt/openwrt) at `dbc8ddaee20e71ac988ba8f9c9a98150ee192b55`,
- the package feeds, as pinned in the parent's `configs/feeds.conf`: [packages](https://github.com/openwrt/packages) `239931a05db436c129b508d421ab9aa385953b01`, [luci](https://github.com/openwrt/luci) `9e20a76d20622946096bccacbe4557ddcc2adcd2`, [routing](https://github.com/openwrt/routing) `519acc39b13a55272937b13dee6c837c9dba1a8d`, [telephony](https://github.com/openwrt/telephony) `bbaeee9aa6d420e2767ceae73c2bdc0772a8d549`, [video](https://github.com/openwrt/video) `4089200dfcc0f7a0448a9b7e3900a250f0c020e2`, and the web UI [luci-cortex](https://github.com/dtechterminal/luci-cortex) `84b3f2857b6669062966e97ef3224ebb40b37ad7`.

`./build.sh prepare build bundle` in this repository fetches all of it and builds the image.

DTTOS is GPL-2.0. Each package in the image has the licence of its project. The firmware of the WiFi chip is MediaTek's, unchanged from [mt76](https://github.com/openwrt/mt76), and not open source: its terms are in `LICENSE.mediatek-firmware`.

**Some things go to other servers**: the names that your devices look up go to Cloudflare and Google (encrypted DNS), and the web UI loads pictures of your devices and the logo of your provider from Ubiquiti (`static.ui.com`). The [README](https://github.com/dtechterminal/dttos-mt41p/blob/v2027.1.1/README.md#what-goes-to-other-servers) has the list, and where to switch each off.

The picture of the router in the web UI is GX Group's product picture. It shows which router is meant, and is not under DTTOS's licence. OpenWrt is a registered trademark of Software Freedom Conservancy. UniFi and Ubiquiti are trademarks of Ubiquiti Inc. GX, Moksha, MayaOS, MediaTek, Airoha and all other names belong to their owners and are used only to say what is meant. DTTOS is not affiliated with or endorsed by any of them.
