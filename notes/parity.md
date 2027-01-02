# Parity with the other DTTOS routers

2026-12-29. The features of a DTTOS router and their state on the MT41P, the most
important for daily use first. The list comes from the pages of the web UI, the tables in
the READMEs of the Richerlink and the Nokia, and the packages in our image. Left out: single
settings that are only a line in a program's configuration, and what only an EN7528 has.

| State | Means |
|---|---|
| **works** | seen on the router. The note is named, `board-facts.md` if none is |
| **on the PC only** | works in the virtual router below. Never tried on the router |
| **not tried** | is in the image, nobody has tried it with this router's image |
| **missing** | is not there |
| **wrong here** | is there, but not right for this router |

**The virtual router**: the root file system of our image, unchanged, on Linux
6.18.71 in an emulated ARM computer without NEON and FPU, like the real one. It has
settings that stay, four LAN ports, lamps and buttons, three made-up WiFi chips and a
USB socket. It has no MT7916, no switch chip, no hardware NAT, no flash and no
fibre. So it shows that programs, settings and pages work, and nothing about speed or
hardware.

**The image on the author's router** was exactly the release v2026.12.1 on 2026-12-29 from 08:04
on. Since 14:08 that day it is a build of the source of v2026.12.2, with another name in it.
It writes the flash, stays over restarts and keeps its settings (`way-back.md`). What was seen
with the files of v2026.12.1: [board-facts.md](board-facts.md#the-release-v2026121). The other "works" in
this table were seen with earlier images of our own. The rows marked * were tried before
2026-12-29 with an image that could not write, and wait to be tried with one that can, unless
they say so.

| Feature | State | Evidence | What is left |
|---|---|---|---|
| Internet over the fibre | missing | without a fibre the receiver runs without a freeze. Nothing was received yet (`fibre.md`) | the steps in `internet-over-fibre.md` |
| Settings that stay | works | still there after ten restarts, a start of stock in between, three crashes and an upgrade, 111 MB are free (`board-facts.md`). A hard reset in a start and in an upgrade led to stock. On the PC also after power cuts (`tests/flash-vm.py`) | a power cut in an upgrade, on the router: end of step 6 in "An image that may write the flash", `way-back.md` |
| Install from the running stock firmware | missing | `install.sh` of the release only says that there is no installer. From a PC, `tools/try-image.sh` writes bank 1 and starts it: used on the router. The steps: [README](../README.md#install) | an installer on the router |
| Automatic way back to stock | works | an image that U-Boot refuses, a hung kernel (a test program in its place), a panic, a hung system, and a system nobody can reach: stock came back each time (`way-back.md`) | a WiFi chip that no longer answers needs the plug pulled. There is no way back when bank 2 is broken. After three crashes in a row the next restart led to stock, 2026-12-29 |
| Internet on a LAN port | on the PC only | setup page with DHCP on LAN 4: address, NAT and DNS for a computer and a WiFi device. Two faults found, 1 and 2 below | try it: choose LAN 4, "Apply settings", and only then plug the provider's box in, see [the order](#the-cable-of-the-providers-box). PPPoE and a VLAN on that port: `tests/lan.sh` tests the settings and addresses, `tests/nat-test.sh` the connection, both on the PC |
| Internet through another WiFi network | not tried | the page and its program are in the image. The router only listened: many networks on both bands. Works on the Richerlink, on 2.4 GHz | everything: this WiFi chip has never been a client |
| LAN | works | one port, 1 Gbit/s | the other three ports |
| IPv6 | works with a VLAN and over PPPoE | 930 Mbit/s each way in hardware, 2026-12-29, against a test program (`tools/nat-test.sh`). Plain IPv6 on the PC only. A DHCPv6 client and server are in the image | addresses from a provider (DHCPv6), plain IPv6 with a second cable |
| DHCP and names in the LAN | on the PC only | addresses, `OpenWrt.lan` | look at it with the first device on the router |
| WiFi | works | both bands, one phone | more devices, another room, 160 MHz |
| WPA3 | works | a phone joined both bands with it, in the mode WPA2/WPA3 (`auth_alg=sae` in the log for each, "WiFi" in `board-facts.md`) | WPA3 alone |
| WiFi repeater | not tried | the page, `relayd` and its settings are in the image. The Richerlink's table does not have it either | everything |
| NAT, firewall | works | 920 Mbit/s, 936 in hardware, on one port | two ports. VLAN tags and PPPoE have 930 Mbit/s in hardware since v2026.12.1, measured 2026-12-29. UDP into PPPoE is in software there (317 to 527 Mbit/s); patch 0037 gives it to the hardware, its values were measured by hand, the image with it runs and was not measured yet. With an MTU below 1500 set by hand switch hardware NAT off |
| Port forwarding, firewall policies, zones, DNS records | not tried | the pages open, nothing was made with them. Policies and DNS records work on the Richerlink | make one of each |
| Blocking a client | not tried | in the image. The web UI's own test passes, with made-up programs | **may fail in silence**: it ends the open connections of the client, and the hardware NAT must let go of them, too. By reading the kernel that takes 1 to 2 seconds (guess). Never tried with hardware NAT on, on any router. Try it during a download, IPv4 and IPv6 |
| Multicast, IPTV | on the PC only | the bridge is set to send a stream only to ports that ask for it, from the first start. `tests/switch.sh` runs the switch driver's repaired code for it | **may fail in silence**: never tried on the switch chip. IPTV of a provider through the router is missing: there is no IGMP proxy in the image |
| Web UI | works | 22 pages without an error | |
| Setup page | works | all ten steps, WiFi left off | with a WAN and WiFi: on the PC only |
| Lamp | works | red without Internet, read from the kernel | white with Internet: on the PC only. The level of the amber LED is a guess |
| Phone calls | missing | the phone pages are left out of the web UI | `phone.md`: drivers and a test script are written, in no image, and nothing ran on the router |
| Guest WiFi, more networks | on the PC only | network with VLAN 10 and its own WiFi, made in the web UI: it gets Internet and does not reach the router's pages | the switch chip with VLANs: a port in the guest network, a tagged port |
| Connections (Insights, Flows) | not tried | in the image since v2027.1.6. What the firewall blocks is recorded from the start, in memory only | everything. The longer history needs a USB drive, and no USB device was plugged in yet |
| Usage per device | wrong here | hardware NAT does not count, so the figures are too low. The web UI says so in Internet, Flow Offloading | how to count in another way is open |
| Smart Queues (SQM) | on the PC only | cake starts. Hardware NAT goes off with it and comes back; that it goes off was also seen on the router. The page gave a wrong reason for that, fault 5 below | the speed on the router: the CPU does all the work then |
| Ad blocking, encrypted DNS | on the PC only | a list with 20,002 names is loaded and its names are blocked. The programs for encrypted DNS run | real lists from the Internet, time and memory for a large one |
| VPN: WireGuard | on the PC only | handshake and data. Uses ARM code without NEON | the speed on the router |
| VPN: IKEv2 for phones and computers, site-to-site tunnels | not tried | in the image after v2027.1.6. All on the processor: the chip has an EIP-93, and our image leaves its driver out (`device.sh`), as nobody has tried it here ([notes](https://github.com/dtechterminal/DTTOS-wrt-main/blob/main/notes/ikev2-vpn.md)) | everything, first the speed. The cores have no AES instructions |
| VPN: Tailscale, AmneziaWG | missing | in no DTTOS image. The pages say so | same as on the others |
| USB disk, file sharing | on the PC only | ext4 and FAT mounted, Windows sharing reads and writes, a wrong password is refused, eject. Fault 3 below | a real stick, speed. The USB controller starts on the router |
| Encrypted USB drives | not tried | in the image after v2027.1.6, on the processor alone ([notes](https://github.com/dtechterminal/DTTOS-wrt-main/blob/main/notes/encrypted-usb-drives.md)) | everything: no USB device was plugged in yet |
| Internet from a phone or a 4G stick | on the PC only | a USB network device becomes the second WAN | a real phone. Sticks that need QMI, MBIM or a mode switch do not work on any DTTOS router |
| Firmware updates in the web UI * | on the PC only | finds the release, takes the right file (`openwrt-airoha-en7523-gxgroup_mt41p-squashfs-sysupgrade.bin`), checks both signatures, and the upgrade itself works on the router from the command line, with and without the settings; a cut-off file is refused (2026-12-29) | try it on the router with the next release. The releases up to v2026.12.2 are not signed: by hand only, with a warning. The key in the image is the parent's |
| Firmware card: which bank, back to stock * | on the PC only | spoke of "slot A" and "slot B", and "Return to stock" sent the user to an installer that this router does not have. Both are repaired in the release, fault 4 below, and looked at on the PC only | look at it on the router. The router's part sends `slot_names` and `installer: false` already |
| Restart, also at a fixed time * | works | ten in a row, by command: OpenWrt comes back in about 42 seconds. A fixed time only as a line in LuCI's "Scheduled Tasks", as on the others | a fixed time was not tried |
| Reset button * | on the PC only | 5 seconds: factory reset. In the first seconds of a start: failsafe. A short press restarts (read in the script) | press it on the router. With an image that keeps settings 5 seconds clears them (read) |
| WiFi button | on the PC only | switches both bands off and on, since 2027-01-01 with the parent's script. On a new router the open default networks stay off (`tests/first-boot.sh`). The parent's WiFi on by default is for the Nokia: this router has no such factory record, and WiFi stays off until the setup page | press it |
| WPS button | not tried | with the parent's script since 2027-01-01: a press lets a device join for two minutes without the password, on home networks with WPA2 or WPA2/WPA3, and leaves `wps_pushbutton` on in their settings (read) | the owner decides whether this router shall have it. Before, it did nothing unless that was set by hand |
| Factory reset in the web UI * | on the PC only | on LuCI's page "Backup / Flash Firmware". Cortex has no button for it, as on the others | |
| Backup and restore * | on the PC only | a backup comes back. Fault 6 below | |
| CPU temperature | works | 71 °C, read from the kernel | the web UI shows it from the parent's patch 170 on: looked at on the PC only |
| Report for a bug | on the PC only | 247 KB. Passwords, WiFi keys, a fibre serial, MAC and IP addresses are blacked out. Had no word on this chip's hardware NAT, repaired | a number of 15 digits without a name (as a SIM card's) stays in it, on every DTTOS router |
| UPnP | on the PC only | the service starts | a game console or the like |
| Dynamic DNS | on the PC only | an update goes out and is accepted, by a made-up provider | a real one |
| Second WAN, failover | on the PC only | a USB network device comes up beside the first WAN, and the first stays in use. A failover was not tried | |
| TR-069 | on the PC only | a session with a made-up server. A firmware from it is refused, as intended | it announces itself with OpenWrt's name and the LAN address, not with stock's: a provider's server may not know it. The owner decides if it is wanted |
| Bridge mode | missing | hidden without the fibre | after the fibre |
| Mesh, 802.11s | missing | the WiFi program could do it, no DTTOS web UI has it. Devices are moved between access points (`usteer` runs) | same as on the others |
| Speed test, latency, WiFi channel advice, client names, statistics | on the PC only | services run, pages show their boxes | the channel advice needs the real WiFi chip |
| More packages | not tried | OpenWrt has a feed for this CPU (`arm_cortex-a7`, looked at on 2026-12-28), it is in the image's list | kernel modules cannot come from there, as on the others |
| Log of the crash before a restart | works | "Crash log" in `board-facts.md` | |
| Smaller settings: fixed addresses, static and policy routes, NAT rules, hidden or shut-off WiFi, MAC filter, faster roaming (802.11r), web UI from the Internet, own certificate | not tried | in the image and in the web UI, the pages open. For a certificate only the upload of files: the package `acme` is not in the image | |
| RADIUS | not tried | the service is in the image. Cortex says that it is not; only LuCI's wireless page knows it | |
| Hardware encryption, hardware random numbers | missing | `board-facts.md` | the random generator gives poor numbers and stays off |

## The cable of the provider's box

The order matters, with every image of ours:

1. Nothing in LAN 4. Start our image, wait until `boot-guard status` says "works and stays",
   open the setup page from LAN 1.
2. Choose LAN 4 as the Internet port. That works without a cable, though the page speaks of
   the port the cable "is plugged into".
3. "Apply settings", wait for "Your network is ready", and then half a minute more: LAN 4
   left our LAN after 3 to more than 12 seconds in the emulator. The page then says that the
   Internet is not connected yet. That is right at this moment.
4. Only now plug the provider's box into LAN 4.
5. **Take the cable out of LAN 4 before every restart and before going back to stock.** Stock
   has LAN 4 in its LAN, with a DHCP server of its own (read in its settings). That is also
   why `boot-guard status` has to say "works and stays" first: an image on trial restarts by
   itself after ten minutes. When it restarts for another reason, pull this cable at once.
   So take the cable out when nobody is near.

Why: until "Apply settings" LAN 4 is a port of our LAN, and our DHCP server answers there. It
looks for another server only once, at its start. Seen on the virtual router, with
the image's own programs and settings, 2026-12-29: a made-up provider's box on LAN 4, and one
device behind it.

| Cable goes in | A new device behind the box | A device that has an address of the box |
|---|---|---|
| before the settings | gets an offer from our router, too. It is good for 12 hours and leads nowhere | our router refuses its address, so it may lose its Internet |
| after them | hears only the box | keeps its address |

In the second case the router got its own address on LAN 4 from the box, and LAN 1 kept its
DHCP server. LAN 4 was moved with the settings that the setup page writes, not in the page.

## Every service, started without its hardware

On the virtual router, 2026-12-28. All start, none crashes and none stops at an
instruction that this CPU lacks. 274 program files were searched for NEON and FPU
code: only the kernel module for SHA-512 has some, and it asks the CPU first.

- Run by default: DHCP and DNS, encrypted DNS, WiFi, SSH, web server, clock, cron, band
  steering, statistics, usage, phones on USB, hardware NAT, lamp, and Cortex's own
  (client names, latency, channel advice, live figures, second WAN, updates).
- Off until switched on: ad blocking, UPnP, dynamic DNS, Smart Queues, RADIUS, TR-069,
  file sharing.

## Packages, beside the image of the Richerlink RH821GWV-DG

268 against 287. Not here: its fibre drivers, lamps, Ethernet, encryption chip and older
WiFi chips. Only here: MT7916, USB, temperature and random generator of the EN7523.
Nothing a user would miss apart from the fibre.

## Faults found, and repaired in the parent

Faults 3 and 6 are the same on every DTTOS router. The others only show here, or on a router
without a WAN port of its own. Seen, and tried again after the repair, on the virtual
router, 2026-12-28. Not on a router. For 1, 2, 3 and 6 that was one run each, and a second
look at them only read the code. "Return to stock" in 4 and the last sentence of 5 were
found later and tried only in the web UI's own tests, 2026-12-29. They are in the release
v2026.12.1.

1. **The setup page took over the USB WAN.** On a router without a WAN port, "Internet
   on LAN 4" moved the connection for phones and sticks to that port. Afterwards a phone in
   the USB socket gave no Internet. (Feed patch 160)
2. **No addresses after the setup page.** With the provider's box on a LAN port at the
   start, our DHCP server stays silent because it hears the other one. It kept
   silent after that port had become the WAN, until the next start. (Patch 0062.) Still
   true: a computer that gets its address from the provider's box does not reach the
   setup page. So choose LAN 4, press "Apply settings", and only then plug the box in:
   [the order](#the-cable-of-the-providers-box).
3. **Windows did not list the router** when the USB disk came after the start.
   (Feed patch 190)
4. **Words of other routers** in the firmware card, and an installer in the dialog "Return
   to stock" that does not exist here. (Feed patches 100 and 120)
5. **Smart Queues**: the page blamed "an automatic recovery" for the hardware NAT being
   off and told the user to write a file. It comes back when Smart Queues goes off, but not
   when the user has switched it off himself: the page says that now. (Feed patch 200)
6. **A power cut within half a minute after "restore"** left 13 empty files in `/etc`,
   passwd among them, and the router did not come up again. That was with settings on
   ext4. Guess: the same with UBIFS, which this router uses. (Patch 0063)

One more was only for other chips: our Ethernet patch kept the driver from loading on
the AN7581 and AN7583. Patch 0035 here, compiled only.

Left as it is: before the setup page has run, the list of WANs says "WAN: No such WAN".

## To try on the router first

**Each of these needs the owner's yes: every start of our own image, every restart, and WiFi
that stays on for a day.** Putting an image on bank 1 writes to the flash: `boot1`, `rootfs1`
and the boot flags (`tools/try-image.sh`). The tests below change the settings, which are in
the flash as well. None needs the laser.

With the release, which is on the author's router since 2026-12-29. In this order:

1. Internet on LAN 4 with the setup page: choose LAN 4, "Apply settings", and only then plug
   the provider's box in. All steps, also those before a restart, are in
   [the order](#the-cable-of-the-providers-box). Then WiFi on, for a day.
2. Two ports: NAT from LAN 1 to LAN 4, and the same with Smart Queues and with WireGuard
   on, for the speeds. With it what may fail in silence: IPv6 in hardware, and blocking a
   client during a download.
3. A guest network on one LAN port, and tagged on another: the switch chip has never
   been used with VLANs. A multicast stream between two ports.
4. A USB stick, then a phone with USB tethering.
5. The WiFi button, and the lamp with Internet: white.
6. Another WiFi network as the Internet, and the repeater.
