# Way back to stock

How to get the working stock firmware back after flashing OpenWrt. **What was tried on a router
was tried on one, the author's. Much of this page ran on a PC only: each place says so.** "The owner" in these pages is whoever the router belongs to: for
your router that is you. `backups/` is each owner's own folder, and git leaves it alone.

Tried on 2026-12-26: writing bank 1, the flags, and the way back after an image
that U-Boot refused, one that hung, and one that ran. After it `boot2`,
`rootfs2`, `art`, `boarddata` and `mtd0` were unchanged (SHA-256). Restoring
bank 1 from the backup has not been tried.

**`tools/try-image.sh <boot.itb> <rootfs.squashfs>` does all of the section
"Writing OpenWrt to bank 1"** and stops when something is not as it should be. To install a
release follow the [install steps](../README.md#install). They use that tool. The steps by
hand in that section only explain what it does.

**The order on every router:**

1. **[Trial A](#trial-a-stock-with-extra-before-any-other-try)**: stock alone, without its
   WiFi driver. Before any image, whatever is in it. Passed on the author's router on
   2026-12-28. Every other router needs its own.
2. An ordinary try of an image, without tests that reset or stop the WiFi chip.
3. Everything else.

## The bank fallback

The router has two banks. Each bank is a pair of UBI volumes: `boot<N>` (FIT
image with kernel and device tree) and `rootfs<N>` (squashfs), plus
`overlay<N>` (UBIFS, settings). The U-Boot environment variable
`active_image` says which bank to boot.

### How the fallback works (from the U-Boot environment)

1. `boot_try < 0`: stable state, boot `active_image` without counting.
2. `boot_try > 0`: decrement `boot_try`, save, boot `active_image`.
3. `boot_try == 0` and `active_image == new_image`: the new bank failed.
   Switch to the other bank (`active_image ^= 3`, which swaps 1 and 2),
   set `boot_try = boot_try_max` (which is -1, the stable state), set
   `new_image = -1`, save, and boot the old bank.
4. `boot_try == 0` and `active_image != new_image`: the flags do not match.
   U-Boot prints "Fallback has failed, stopping boot!" and **stops for good**.
   No way back from there is proven. Two broken banks do not end here, they
   end in an endless restart loop; only wrongly set flags do. So the flags have
   to be set together and read back.

The stock init script `/etc/init.d/ack_boot_success` (START=99) sets
`boot_try = boot_try_max` at the end of every start. On this unit
`boot_try_max = -1`. It does not look at the bank. **Flags for bank 1 that are set
while stock is still starting therefore become 1, 1, -1, and U-Boot then starts
bank 1 for ever, without a way back.** SSH answers long before that script runs.
Stock has finished when `/var/run/boot_complete` is there: its last script
writes it. (Read in the stock files, 2026-12-27. It has not happened.)

### Current state of the author's router

- Since 2026-12-29: 1/1/1, OpenWrt in bank 1, set again after every good start. `extra` keeps
  stock's WiFi driver out. Before that 2/2/-1, stable on bank 2.
- Bank 1 had a stock firmware before, too.
- Bank 2 is the working stock firmware. **Do not overwrite bank 2.**

On another router it can be the other way round: step 0 below looks.

## Writing OpenWrt to bank 1

OpenWrt goes to bank 1, and the fallback protects bank 2. **Use `tools/try-image.sh`: it does
all of this and checks more. The steps are here to explain it.** Every step needs the
owner's yes. The commands run on the router, in stock from bank 2.

0. **Only when stock runs from bank 2.** This only reads:

   ```
   fw_printenv active_image new_image boot_try boot_try_max
   [ "$(awk '$5 == "/rom" { print $3 }' /proc/self/mountinfo)" = "$(cat /sys/class/block/ubiblock0_5/dev)" ] && echo "running from rootfs2"
   ```

   It has to say 2, then 2 or -1, then -1 and -1, and `running from rootfs2`. The tool looks
   at all of that. **If your stock runs from bank 1, stop here.** Step 4 would empty the
   kernel of the firmware that is running, without an error. After that only bank 2 is left,
   and nobody knows what is in it. Nobody has tried a way for such a router.

1. **Back up the whole flash of your router**: `mtd0` and all UBI volumes, not only bank 1
   ([how](../README.md#4-a-complete-backup-only-reads)). Nobody else's backup can replace it:
   `art` holds the calibration of this one router. Done on the author's on 2026-12-26.

2. **Before anything is written**: unplug the fibre and put the dust cap on. It
   stays off for the whole test. The boot guard and our kernel hold the laser
   off, but no light was ever measured. `try-image.sh` at least refuses to go on
   when light arrives or stock's transmitter is on.

3. **Copy the two files** to `/tmp` on the router. The stock firmware has no SFTP
   server, so `scp` needs `-O`:

   ```
   scp -O boot.itb rootfs.squashfs root@<router>:/tmp/
   ```

   Then compare `sha256sum` on both sides.

4. **Write them** the way stock's upgrade does. First check that
   `/sys/class/ubi/ubi0_2/name` says `boot1` and `/sys/class/ubi/ubi0_4/name`
   says `rootfs1`.

   ```
   ubiupdatevol /dev/ubi0_2 --truncate
   ubiupdatevol /dev/ubi0_2 /tmp/boot.itb
   ubiupdatevol /dev/ubi0_4 --truncate
   ubiupdatevol /dev/ubi0_4 /tmp/rootfs.squashfs
   ```

   - **File larger than the volume** (`boot1` 3,682,304 bytes, `rootfs1`
     21,839,872): resize between the two commands, always by name, never by
     number. Never make a volume smaller than it is as shipped.

     ```
     ubirsvol /dev/ubi0 -N boot1 -s <size of the file in bytes>
     ```

   - **"Device or resource busy"**: something has the volume mounted. Stock
     mounts the other bank for a moment now and then. Look with
     `grep ubiblock0_4 /proc/mounts`. **If the path is `/` or `/rom` you are in the wrong
     bank: stop.** Do not restart then, and see step 0. Else `umount` the path it shows, and
     try again. If nothing is mounted, wait a few seconds.
   - Read both volumes back and compare the SHA-256 over the file's length.

   Losing power up to here is harmless: the flags still say bank 2.

5. **Set the boot flags**, only when `/var/run/boot_complete` is there (see
   above). All three in one call and in the order stock uses
   (`iopsys_set_bootbank`), together with `extra`, then read them back:

   ```
   printf 'active_image 1\nnew_image 1\nboot_try 1\nextra module_blacklist=mt_whnat\n' | fw_setenv --script -
   fw_printenv active_image new_image boot_try boot_try_max extra
   ```

   It must print no error, and then **1, 1, 1, -1 and
   `module_blacklist=mt_whnat`**. The newline at the end matters: without it
   `fw_setenv` drops the last line and still saves the others. With `new_image`
   missing, U-Boot would start bank 1 once and then stop for good. **So never set one
   flag alone, and never `boot_try=-1` together with `active_image=1`.** `extra` keeps
   stock from hanging on a dead WiFi chip when it comes back, see "A dead WiFi chip"
   below. **Do not start an image without it.**

   Tried on 2026-12-26 with stock's own `fw_setenv` on the PC, on copies of the
   two environment volumes: the command sets these three and changes nothing
   else, the one below undoes it, and without the newline `new_image` did stay
   at 2. The same on 2026-12-27 with `extra` as the fourth.

   If anything differs, **do not pull the power**. Put it back and read it again:

   ```
   printf 'active_image 2\nnew_image 2\nboot_try -1\nextra\n' | fw_setenv --script -
   ```

   The word `extra` without a value deletes that variable. Leave the word out when stock
   had `extra` before this call: then the chip may be dead already.

   `tools/try-image.sh` does this by itself, and says "put back" only when it has read
   the right values afterwards. When it says **"NOT known that they are right again"**, for
   example because the connection was lost, look as soon as the router answers. They have
   to be 2, 2 and -1. If nothing answers for five minutes, pull the plug all the same:
   `fw_setenv` saves all or nothing (tried on the PC), so what comes is stock, or the
   image once and stock after it.

6. **Start**: `sync`, read the three flags and `extra` once more, and `reboot` only
   when they are as in step 5. The router is back after about 95 s, with
   OpenWrt or with stock. A warm restart may leave the fibre optics set up by
   stock; to rule that out, pull the power instead. `tools/try-image.sh
   --no-restart` does everything up to here and then says what to do by hand
   (2026-12-27: tried on the PC only, with a made-up router).

### If OpenWrt works

**The published images write their own bank, the settings and the boot flags, and stay**, see
"An image that may write the flash". A restart does not bring stock back. For that:
`boot-guard stock`.

Such an image sets `boot_try=1` after each healthy start. Not -1: with -1 a failure at a
later start has no fallback.

**Earlier trial images** did not write the U-Boot environment, and the `ubi` partition of the
first ones was read-only. The next restart went back to stock in bank 2 by itself. That was
intended. An image without `fw_setenv` still does that.

### If OpenWrt does not come up

**Take the fibre out if it is in. Wait five minutes. If nothing answers then, pull
the power plug, wait half a minute, and put it back in.** The next start of a trial
is stock all the same. An image that had been found good starts once more: then see
"Settings that lock OpenWrt out". Only when OpenWrt has said that bank 2 is not
whole, do not pull the plug: see "When bank 2 is not whole".

The flags lead back to bank 2 by themselves. That does not yet mean that stock comes
up there, see below the table. What restarts the router:

| What goes wrong | What restarts it | Tried |
|---|---|---|
| U-Boot refuses the image | U-Boot restarts | yes |
| The kernel hangs | the watchdog, started by the boot guard in front of the kernel, after 34 s | yes, with a test program |
| The kernel panics | it restarts itself after a second | yes, 2026-12-27, a forced panic with hardware NAT on: stock was back after 80 s |
| The system hangs | the watchdog, 30 s after procd stops feeding it | yes |
| It runs but nobody can reach it | `/sbin/boot-guard`, 600 s after the start without `boot-guard keep` | on the router, 2026-12-27: stock was back 11 minutes after the restart, without a hand on it. Not when bank 2 is broken on the chip: then OpenWrt goes on |
| `boot-guard` hangs itself, because the flash never answers | its second timer, about 13 minutes after the start | on the virtual router only, 2026-12-27 |
| Our UBI cannot attach the flash at all: both copies of its table are lost, or the whole chip reads as empty | no root file system, so a panic: after a few seconds | on the virtual router only, 2026-12-28 |

At the restart U-Boot finds `boot_try=0` and `active_image` equal to
`new_image` (both 1), changes to bank 2, sets `boot_try=-1` and starts stock.
Pulling the power does the same.

**A restart is not a power cut.** All of the above are warm restarts: the CPU starts
anew, but a chip nobody resets stays as it is. Seen on the router on 2026-12-27, with
a trial image for the WiFi offload ([wifi-offload.md](wifi-offload.md)):

- After a test that resets the whole WiFi chip the router froze, and the watchdog
  restarted it at 17:49. The flags did what they should: U-Boot started stock's
  kernel from bank 2. That one got stuck while it loaded its WiFi driver, because the
  registers of the MT7916 did not answer (the kernel log in memory of the last of
  these starts). Its Ethernet never came up.
- The router restarted every 74 s, for about 12 minutes. The last of these starts
  then stayed as it was for another 12, without a packet.
- The owner pulled the plug at 18:12:49, and stock came up at once. `boot2`,
  `rootfs2` and `art` were as in the backup.

Not known: how the chip got there, whether anything but that test can do it, why ten
starts ended by themselves and the eleventh did not, and why another freeze the same
day, at 14:47, came back to stock without help. A guess: any hang, panic or crash
while the WiFi chip is busy can end like this. The panic in the table did not.

Neither `boot-guard` nor the flags can help there. Both have done their part when
stock's kernel starts, and a restart from there again is only a warm one. The flags
stand at 2/-1/-1 in that loop, so it does not lead back to OpenWrt, and U-Boot
writes nothing. `boot-guard stock` therefore says when to pull the plug.

So somebody has to be at the plug for every trial with the WED, and **after a freeze the plug
comes first, not another restart**. Since patch 0029 our image no longer does that reset (on
the PC only). The variable `extra` keeps stock's WiFi driver out after a try.

Then read in stock what our kernel said last:
`cat /sys/fs/pstore/console-ramoops-0`. The return timer writes the network
state and the user log there before it restarts. Every further restart writes over
it. It lived through the short power cut at 18:12, a longer one can clear it.

If a firmware has set `boot_try=-1` itself and fails later, a power cycle starts
the same bank again. No way out of that is proven, which is why ours must not.
An image that may write puts the flags right at the beginning of every start,
whatever they were. One that may not can only say so, in `boot-guard status`: "Every
start is OpenWrt, and this image cannot change that." The same goes for an
environment of which both copies are lost. With flags that would stop U-Boot for good
(`boot_try` 0 and two different banks) the return timer does not restart, and the
status says so.

### When bank 2 is not whole

That is: while OpenWrt runs, `boot-guard` says "The stock firmware in bank 2 is not
whole", or `rest_sums` (`tools/write-test.sh`) shows another sum for `boot2` or
`rootfs2`. **OpenWrt runs from bank 1 and from memory. After a restart into a broken
bank 2 nothing runs any more**: U-Boot finds a wrong check sum there, and does so again
at every start. It never goes back to bank 1 (seen in the emulator with the router's own
U-Boot, 2026-12-27, 4 of 4).

Nothing of ours can have written there, and nothing of ours can: our kernel refuses it,
to a command by hand, too. See "What our UBI may write" below.

1. **`boot-guard keep`, before anything else.** Without it the return timer restarts
   the router after ten minutes. No restart, no plug, no `boot-guard stock`, no
   `sysupgrade`. No other tests either: a crash is a restart, too.
2. **Read bank 2 from the chip itself.** `rest_sums` reads through our UBI. What that
   has seen wrong at the start stays wrong until the next one, though the chip is all
   right. This reads past it, puts the volumes together by the headers on the flash as
   U-Boot does, and looks twice before it says that something is broken:

   ```
   . /lib/upgrade/mt41p-bank.sh
   mt41p_stock_ok read && echo "bank 2 is whole" || echo "BROKEN: $MT41P_WHY"
   dmesg | grep -E 'not clean|spi-nand'
   ```

   Save `dmesg` on the PC. `boot-guard` asks the same question before it says that bank 2
   is not whole, so then this only says it once more.
3. **It is whole**: stock will start. Do `rest_sums` once more. `boot-guard stock`, look
   at `rest_sums` there, and start no image that may write until it is known why our UBI
   saw something else.

   `boot2` has a check sum for each of its parts, and they are compared. `rootfs2` has
   none: a lost page and one that cannot be corrected are found, single wrong bits that
   the chip does not report are not. So when only the sum of `rootfs2` stays wrong in
   `rest_sums`, read it once more after `echo 3 >/proc/sys/vm/drop_caches`. U-Boot does
   not check `rootfs2` at all. Stock's kernel starts from it, and what is broken in it
   shows only there.
4. **It is broken on the chip, and the image has `fw_setenv`**: `boot-guard keep` has made
   OpenWrt the next start, once, and does so again after every good start. The router
   works on like that. But a start that fails or loses its power in the first minutes
   leads to bank 2, and that is the end. So nothing that is not needed: no restart, no
   upgrade, no test.
5. **It is broken, and the image has no `fw_setenv`**: the next start is bank 2, and
   nothing in that image can change it. Leave the router running and ask first.

**Writing bank 2 back.** No image can do that as it is built, on purpose. It takes one
whose device tree names `boot2` and `rootfs2` among the volumes that may be written
(`dttos,ubi-writes`), and `device/check-image.sh` refuses such a one. Nobody has built
it. Only `boot1` would be another one, and `ubiupdatevol` can write that while OpenWrt
runs. But then the router has to restart once with a broken bank 2, and if that start
fails, nothing helps. **The owner decides that, and nobody else.** On the virtual router
those two names were all it took (2026-12-28): `boot2` written back from the backup,
and the router's own U-Boot started it. Not tried on the router.

What `boot-guard` does by itself: before its timer or a third crash leads to bank 2 it
reads all of it, as in 2. When that is broken it goes on with OpenWrt, even if nobody
can reach it, and an image that can write the flags sets them to 1/1/1. The status and
the kernel log say so. The web page does not say it in words: it calls the state one that
it does not manage, and stock "Not marked valid". It does not promise stock then any more
(see "What the web page cannot say yet"). The stock firmware from the backup passes (no
false alarm, on the PC).

For `art`, `boarddata` and `mtd0` the same goes: no restart before it is clear what has
happened. A wrong `mtd0` may be the end of the router at the next start. Another sum of
the environment, or "CANNOT BE READ": see "A lost U-Boot environment" below.

## An image that may write the flash

**One without `fw_setenv` has been on the router, in the night of 2026-12-28 to 29.** Steps 1
to 5 below went well there: our driver writes this chip so that U-Boot and stock can read it
(`board-facts.md`, "Writing with our own kernel"). **One with it (step 6) is installed since
2026-12-29.** Restarts, crashes in a row, upgrades and settings that stay went well there.
What was not tried is at the end of step 6. Every fault of the flash was tried on the PC
only: `tests/bank-model.sh` lets every single step go wrong, with U-Boot's
own script and the real `fw_setenv`. `tests/flash-vm.py` runs a built image with OpenWrt's
UBI and UBIFS on a made-up flash and pulls the plug in the middle of writes. Its story
`random` lets the flash be read wrong, any page at any time, and then asks the router's own
U-Boot. `tests/uboot-start.py --flags` runs the script in the real U-Boot for all settings
of the flags. The code is in `device/files`.

**Before such an image goes on the router**, `tests/flash-vm.py` passes on exactly
this image, not on one like it. For a release that is done before it is published. Then
`WRITABLE=1 KERNEL_CONFIG=<.config of its kernel> tools/try-image.sh`. That refuses an
image with `fw_setenv`, which stays when it runs well: such a one wants
`WRITABLE=flags`, and only in the last step below. The script prints which kind of
image it is and its check sum, because the files all have the same names.

First what can be learnt without writing, all from `tools/write-test.sh`:

- `read_test`, in any image and in stock: reads the whole flash and says whether
  bits had to be corrected and whether empty pages read as empty. It also counts the
  blocks that do not begin with UBI's header. There may not be more than bad ones, or
  it says "STOP".
- `read_volumes`, in an image that cannot write, soon after its start. **It has to say
  "good: a clean start". Otherwise no image that may write is started**: such a one
  would not write either, and would only be a trial with nothing to try. Our kernel says
  at every start whether it was clean, in an image that cannot write, too. So this shows
  what the real chip looks like before any other image is there.
- `rest_sums`, in stock: check sums of `boot2`, `rootfs2`, `art`, `boarddata`,
  `mtd0`, and of the environment without the boot flags and `extra`. They have to stay
  the same in every step from here on. For the first five the backup says what they
  are. It does not print the environment. It also prints the number of bad blocks,
  which has to stay the same, too: a driver whose erasing fails marks good blocks as
  bad for good, for stock as well.

**The owner has to know**: `boot1`, `rootfs1`, `rootfs_data` and the two copies of the
environment are not all that such an image writes. With them goes **UBI's table of all
volumes**, for each update four times. Nothing starts without it. There are two copies,
written one after the other, and each is read back at once. Bank 2, `art`, `boarddata`
and the others are not touched, not even moved.

Then writing is proven in this order, each step with the owner's word. Steps 1 to 5 passed on
the router in the night of 2026-12-28 to 29:

1. An image that may write but has no `fw_setenv`: every start is a trial. As
   long as there is no volume for the settings, a start of it without any test
   writes nothing at all (counted on the virtual router, 2026-12-28).
2. `write_test_block` of the same file in it: one block of `boot1`, and no volume
   table. Then `write_test_read_block` in stock: can stock read it? `boot1` is not
   whole after that: stock has to find something that was not there before. Write
   it again.
3. `write_test_block same`: the last block of the kernel's image, written again with
   what is in it. Then choose OpenWrt in stock without writing `boot1`: can U-Boot
   read it? When it cannot it refuses the image (tried in the emulator with single
   bytes changed in that block, 2026-12-27), and stock comes back.
4. `write_test`: all of `boot1` six times, and with it the volume table. The last
   time it writes what was there before, so OpenWrt can be chosen again without
   writing `boot1`. Also with the plug pulled in the middle.
5. The volume for the settings.
6. The image with `fw_setenv`. **Here `boot-guard keep` does not come first**: it would write
   1/1/1 at once and end the judging. `read_volumes`, then wait for "OpenWrt works and stays"
   and look at the flags. Passed on the router on 2026-12-29: the first start, stock and back,
   ten restarts, three crashes in a row, `sysupgrade` with a cut-off file, with settings and
   with `-n`. Then, with the release, two hard resets (`sysrq b`: nothing is written to the
   end, nothing is unmounted), and stock came up both times:
   - 51 s after a start, before it was found good,
   - in the middle of a `sysupgrade`, while it wrote `rootfs1`, which was marked as half
     written afterwards. `tools/try-image.sh` then refused to install, twice. First as it
     should: the start before had not ended by a restart, so the WiFi chip could have been
     dead. The kept log showed nothing of the kind, and stock was restarted once more. Then
     because stock's program for the fibre does not start with a half written `rootfs1`
     (`board-facts.md`, "Fibre at the time"). That was a fault of the tool.
     Corrected on the same day, and the corrected tool installed the release in this very state.

   **Not tried on the router: the same two with the power cable** (2026-12-29: the resets were
   taken as enough). What a reset leaves out is a chip that loses its power in the middle of a
   write. That was tried once, while `boot1` was written (step 4), and on the PC at many places
   of an upgrade.

**From the first image that may write on, up to step 5, three things come first in every start:
`boot-guard keep`, then `read_volumes`, and `rest_sums` before every `boot-guard stock`.**
When `read_volumes` does not say "a clean start", nothing was written and nothing can be:
no test then, but `dmesg` on the PC and back to stock. When a sum differs: "When bank 2 is
not whole".

Two lines about UBI are red and mean nothing: `mtd1 is already attached to ubi0` and `UBI
error: cannot attach mtd1`. OpenWrt tries a second time to attach what is attached
already. They are in 20 of the 21 kernel logs that were kept (read in them, 2026-12-28).

After step 2, and after a `write_test` that was cut off, **`boot1` is not whole. Write it
again first** (`tools/try-image.sh`) before OpenWrt is chosen. Chosen all the same with
1/1/1, U-Boot refuses it, and stock comes at the start after that (4 of 4 in the
emulator, 2026-12-27). With 1/1/-1 there is no way back.

The write tests use `boot1` while OpenWrt runs, so the next start has to be stock.
They look at both copies of the environment and refuse when it is not. With
`boot_try=-1` they would leave a bank 1 that does not start and no way to bank 2
(seen on the virtual router, 2026-12-27, before they looked).

After each step stock has to come up, and `rest_sums` has to say the same there.

| Flags (`active_image`/`new_image`/`boot_try`) | Next start |
|---|---|
| 1/1/1 | OpenWrt, once. Written after each good start |
| 1/1/0 | stock. So it is from U-Boot's start of OpenWrt until that start is found good, and during an upgrade |
| 2/2/-1 | stock from now on: `boot-guard stock` |

- **A good start** (`/sbin/boot-guard`): the router can be reached for 60 s in a
  row, within 600 s. At the first start of an image that means LAN address, web
  server, SSH unless switched off, and an answer from a device on the LAN or
  from the WAN's gateway. Later an address and one of the two servers do.
  Without that it restarts into stock.
- **Power lost before that**, in the first three minutes or so: stock comes up.
  Choose OpenWrt again there with the three flags.
- **Crashes**: after three in a row, each after a start that was good, the try
  is not given back and the next start is stock. The count is in the environment
  variable `mt41p_start`, ours, together with the first letters of a check sum
  that tells one image from another. A restart on purpose and a power cut set it
  back to 0. A crash is known by the kernel log it leaves in memory. A short power cut
  can leave it there, too (seen once, `board-facts.md`), and then counts as a crash. So does
  the first start after stock in the images before the release (mended in it, seen on the
  router on 2026-12-29). And once a restart left it so that it could not be read: a crash
  like that would not be counted, and the count begins anew (read in the script, 2026-12-29).
- **Upgrade** (`sysupgrade`, or the web UI): 1/1/0, write `rootfs1` and `boot1`,
  read both back, settings, 1/1/1. It refuses an image for another router, one
  that is too large, a read-only flash, an environment it does not know, and a
  bank 2 that is not whole. `-F` does not change that. It never makes,
  removes or resizes a volume. It also refuses when a start does not use the saved
  settings, see "Settings that look gone". **Save a backup of the settings on the PC
  first** (`sysupgrade -b`, or the web UI): towards the end their volume is emptied and
  written again, and in between they are only in RAM. When the power goes in this short
  moment they are lost. The router itself is not: stock comes up, and bank 1 holds the new
  image (on the virtual router, 2026-12-28: lost when the power went at writes 7650 to 7800
  of 7854, kept at 7840).
- **A start that was not clean**: nothing is written, and the next start is stock. See
  "What our UBI may write".
- **A flash error while it runs**: UBI becomes read-only until the next restart. **What is
  changed from then on is not saved**, though the web UI takes it. `boot-guard status` says
  so, and the web page calls the state one that it does not manage. The flags
  stay as they are. After a good start they say 1/1/1, so the next start is OpenWrt
  once more, `boot-guard stock` cannot change that, and says so. To get to stock:
  restart, and pull the plug 30 to 60 s after that.
- **Settings** are in the volume `rootfs_data`. `tools/make-settings-volume.sh`
  makes it, once, from stock. Without it they stay in RAM. When it is damaged
  OpenWrt starts with an empty one.
- **Settings that look gone**: the volume can be mounted and still not be laid over the image.
  OpenWrt's own start script then takes the RAM, with the image's settings, and says so
  only in the kernel log. Seen on the virtual router with a full volume after a pulled plug
  (2026-12-28: 3 of 38 times on small volumes, never on one of 128 MiB in 9 tries). Now
  such a start has a copy of the saved `/etc` in RAM, `boot-guard status` says what
  is wrong, and `sysupgrade` refuses, unless it is to go without the settings (`-n`). What
  to do: `df /overlay`, delete something large below `/overlay/upper`, restart. What is
  changed before that is gone then. A backup made in such a start has the saved settings
  below `/etc`, and nothing from outside of it.
- `boot-guard status`, `boot-guard write` (see "A flash that is odd for good"),
  `boot-guard keep` (do not wait for the check),
  `boot-guard more` (ten minutes more from now on), `boot-guard stock` (into stock,
  for good; not when bank 2 is not whole).

For the owner to decide: an image that has worked before could get `boot_try=2`
instead of 1 after a good start, so that one power cut during a start does not
lead to stock. In return a start that hangs would be tried once more before stock
comes back, and `boot-guard` would have to be changed for it. Not tried.

### What the web page cannot say yet

The card "Firmware slots" in Settings, Management is the parent's (`cortex/slot.js`). It has
sentences for three states, and none for a flash that has a fault. `tests/flash-vm.py page` draws it
with the image's own `slot.js` in 13 states and compares it with what the router's own
U-Boot then does. Nothing in it is wrong about a bank 2 that is not whole any more. These
are not so, and only the parent can change them (2026-12-28):

- **"unless you keep OpenWrt" and the button "Keep OpenWrt"** in a start that cannot write the
  flags: a read-only image, and one that is held. The button then says why not. The page would
  have to look at `can_keep`.
- **"Next start: Slot -1"**, when the next start is a bank 2 that is not whole, or when nobody
  can tell. The page would have to know a `next_slot` that is `null`. The same for
  `default_slot`: it says "OpenWrt" then.
- **"Automatic return to stock"** for a restart that leads to OpenWrt again (`boot_try` -1 and
  an image that cannot change it). It would have to look at `next_slot`.

Since 2027-01-01 a new image that is still judged is "checking": the page says so and has no
buttons. Only one that was not found good is asked about ("Use it anyway", "Go back"). Not tried
on the router or the virtual one yet; `tests/slot-state.sh` covers the plugin's side.

And it does not show `note`. In it are the words of `boot-guard status`, whenever something is
not as usual: nothing is saved any more, the saved settings are not in use, a start was not
clean, bank 2 is not whole. Until the page shows them, `boot-guard status` over SSH is the
only place that says it in words.

### What our UBI may write

Five rounds of checks on the PC each found another rare misread that let UBI destroy
bank 2 or the whole flash (2026-12-27 and 28). UBI as Linux has it erases every block
whose header it cannot read, writes the table of volumes anew when a copy looks wrong,
and moves blocks of any volume. All of that rests on what it has read once. So these
are rules of the kernel now (patches 0016 and 0017), and not one repair for each case.
Everything here was tried on the virtual router and with the router's own U-Boot in the
emulator. On the router every start with it was clean until now, and nothing but our own
volumes had changed after steps 1 to 5 above (2026-12-29).

1. **A clean start, or no writing.** UBI writes nothing while it looks through the flash.
   It reads every header twice. Only when nothing at all was odd it may write
   afterwards, and says `a clean start: our own volumes can be written`. See below.
2. **Only our volumes.** The device tree names them: `env1`, `env2`, `boot1`, `rootfs1`
   and `rootfs_data`. `overlay1` and `lastlog` are not on the list, because nothing of
   ours writes them. The partition itself is read-only for everybody. UBI gets past that
   in three functions, to write, to erase and to mark a block as bad, and each of them
   asks first whether the block is ours. A block is ours when it belonged to one of these
   volumes at the start, to the table of volumes, or was free and all of it read as empty.
   And before each erase the header of the block is read again: it has to say itself that
   the block is ours. One without a header that can be read is not erased, not used, and
   not marked as bad: that would be for good. U-Boot cleans that up at the next start. A
   volume that is not ours cannot even be opened for writing, also not while a start is
   held (below). So a mistake further up ends there, and so
   does `ubiupdatevol` on `boot2` or `ubirmvol` by hand. No volume can be made, removed,
   renamed or made larger or smaller.
3. **Nothing is moved**, neither because of bits that had to be corrected nor to wear all
   blocks alike. The highest number of erases in the kernel logs of the router is 3, and
   UBI begins to move at 4096 (read in the logs, 2026-12-28). New data still goes to the
   free blocks that were used least. The price: a block of ours that reads with more and
   more wrong bits is not renewed until it is written the next time.
4. **Numbers have gaps.** Each block that is written gets a number, one higher than
   the highest there is. When UBI missed the newest block at the start, it gave its
   number a second time, and U-Boot refuses a flash with two of the same, for good. Now
   the first number is 1024 higher, and from write to write it goes up by 16. The second
   part is for U-Boot: when **it** does not see the block that OpenWrt wrote last, it mends
   what it takes for the newest state with a few blocks of its own (about six, read in
   its source and seen in the emulator), and they get the numbers after the one before. In the
   emulator one such look at the last block after `boot-guard keep` was enough for a router
   that does not start any more. With steps of 16 it starts (18 of 18, 2026-12-28).
   U-Boot and stock only ask which number is higher, and whether two are the same. They
   have 64 bits, so 16 at a time never run out.

   **What this does not help against**: U-Boot and stock go on counting one by one. When one
   of them has written last, for example `fw_setenv` in stock, and U-Boot does not see that
   block at the next start, the numbers can still be the same. That was so before ours, in
   every start of the router, and nothing of ours can change it. How often this chip is read
   wrong like that is not known. It was never seen on the router.
5. **Everything written is read back** (`every write is read back` in the kernel log).
   When the flash holds something else, UBI becomes read-only there and then until the
   next start, and nothing is saved until then. What this cannot find is a write that our driver can read and U-Boot or
   stock cannot. That is what steps 2 and 3 above are for, before our driver writes the
   table of volumes.

What reading back costs, counted on the virtual router (on the router `boot1` was written
six times in 43 s, 2026-12-29; the other times are not known): a changed setting reads 1 to 1.5 MB, new boot flags 12 MB, because the
environment is looked at again and again, `boot1` 26 MB, and a file of 4 MB on the
settings' volume 148 MB, because after every page UBI looks at the whole rest of the
block. Reading every header twice makes the start
longer: the look takes 6.4 s on the router, 2.9 s before (confirmed 2026-12-28).

**A start that was not clean.** U-Boot has a UBI of its own. It has looked through the
flash just before, and cleans up what a power cut can leave. So whatever is still odd
is a fault of the chip, of U-Boot, or of our reading. Odd is: a block that is left over
or whose header cannot be read, or reads differently twice, or only with an error; a
copy of the table of volumes that is missing, damaged or not like the other one; a
block missing in `env1`, `env2`, `boot1`, `boot2`, `rootfs1` or `rootfs2`; a block of a
volume nobody knows. Bits that were corrected are not odd: the data is right, nothing
is moved because of them, and an ageing flash would never be written again.

Then the kernel log says `NOT CLEAN in <n> points: nothing is written until the next
start`, and what was odd in lines with `not clean:`.

- OpenWrt runs, with the settings that were saved last. What is changed now is in RAM and
  gone at the next start. `sysupgrade` refuses.
- `boot-guard` judges the start as always and lets it stay. U-Boot had set the flags to
  1/1/0 before our kernel ran, so **the next start is stock**, without anything being
  written. `boot-guard status` says so. So does the web page, but for the words about
  "Keep" (see above).
- From stock OpenWrt can be chosen again by hand. When the wrong look was a passing one,
  that start is clean.
- When the flags do not lead to stock, or bank 2 is broken on the chip itself,
  `boot-guard` lets UBI write all the same, our own volumes only. Without that the next
  power cut would end in a router that starts OpenWrt for ever or not at all.

A restart into stock instead would be worse: nobody could look at the flash with our
driver, and it would tell nobody why. Only when UBI cannot attach at all, because both
copies of the table are lost, the chip reads as empty, or two blocks have the same
number, there is no root file system. The kernel panics, restarts, and U-Boot starts
stock.

**A flash that is odd for good**, for example with one block whose header can never be
read again: then every start is like that. OpenWrt can be used, but has to be chosen in
stock each time. Somebody who has looked at the lines with `not clean:` and finds them
harmless can let it write, for this start:

```
boot-guard write
mkdir -p /tmp/saved2 && mount -t ubifs ubi0:rootfs_data /tmp/saved2 && sysupgrade -b /tmp/saved2/upper/sysupgrade.tgz; umount /tmp/saved2
```

The second line saves the settings of this start for the next ones. After
`boot-guard keep` the next start is OpenWrt again, once.

Whether it stays like that depends on the block. A free one, or one that is left over,
U-Boot erases at its next start, and after that all is well. But **when a page with a header
can never be read again, every start is held**: four in a row in each of 11 cases in the
emulator, in free blocks, in bank 2, in our volumes and in both copies of the table of
volumes (2026-12-28). U-Boot does not erase a block that still holds data, and erasing does
not cure a page that is broken. Nobody is locked out. OpenWrt runs each time, and the two lines
above and `boot-guard keep` work each time. But they have to be given at every start, or the
next one is stock. A page that is broken behind the headers holds no start.

An image that cannot write says it, too, when a start was not clean: in `boot-guard status`
and in `read_volumes`.

**What stays**: U-Boot and stock have a UBI of their own, which erases what it cannot
read, as in every start until now. Nothing of ours can change that. A block at the very
end of `boot2` or `rootfs2` that is missing is not seen at the start. Our UBI looks
behind its header before it writes there, finds it full, and takes another one. Even when
all of it reads as empty for good, it is not erased. And `boot-guard` finds that when it
reads bank 2.

UBI also has a "fastmap", a summary of the flash that is written next to everything
else. U-Boot has it built in, our kernel does not (`CONFIG_MTD_UBI_FASTMAP`), and
`device/check-image.sh` refuses it. The kernel logs of 19 starts show none on the
flash.

When a power cut had hit one of the two copies of the volume table, the router's own
U-Boot took the good one in the emulator, at every place that was tried (2026-12-27).
That it does so on the router is a guess.

**Choosing OpenWrt by hand in stock**: take the fibre out first. Only when `/var/run/boot_complete` is there,
and with the flags read again in the command that restarts:

```
[ -s /var/run/boot_complete ] && printf 'active_image 1\nnew_image 1\nboot_try 1\nextra module_blacklist=mt_whnat\n' | fw_setenv --script -
sync; [ "$(fw_printenv -n active_image)/$(fw_printenv -n new_image)/$(fw_printenv -n boot_try) $(fw_printenv -n extra)" = "1/1/1 module_blacklist=mt_whnat" ] && reboot
```

When it does not restart, put the flags back as in step 5 above.

**Settings that lock OpenWrt out**. An image that has worked before counts as good
as soon as it has an address and SSH or the web server runs. It does not ask
whether anybody can reach them, or a router with nobody connected would fall back
to stock. So with a firewall that lets nobody in, or an address nobody knows,
**OpenWrt stays, and stock does not come back by itself**. Do this:

1. Pull the plug and put it back in.
2. After 30 to 60 s pull it again. OpenWrt must have started by then, and must not
   have been found good yet: that takes at least 60 s from the moment its servers
   run. (The times are a guess for the router. On the virtual router, 2026-12-27,
   the plug pulled in this time led to stock.)
3. Put it back in: stock comes up.
4. Empty the volume of the settings there, or the next try starts with the same
   ones. By name, never by number (tried on the virtual router, 2026-12-27):

```
for d in /sys/class/ubi/ubi0_*; do
	[ "$(cat $d/name)" = rootfs_data ] && ubiupdatevol /dev/${d##*/} --truncate
done
```

OpenWrt then starts with new settings. Only when neither SSH nor the web server
runs, when there is no address at all, or at the first start of an image does
stock come back by itself, after ten minutes.

**A lost U-Boot environment** (both copies): U-Boot starts bank 1 for ever, with
a built-in one that asks for the configuration `en7523-sutlej` (read in `mtd0`,
2026-12-27). OpenWrt has it, too, from patch 0015 on, and `boot-guard` makes a
fallback again. Without it: a restart loop, no way back known.

**`fw_printenv` says "Cannot get UBI information"**: writing one copy of the
environment was cut short, UBI does not let anybody read it, and the program gives
up though the other copy is good. U-Boot takes the other one (its messages say
so; not tried) and writes this one anew when it next saves. It saves only when
`boot_try` is 0 or more. An image with `fw_setenv` copies the good one over it by
itself, at every start and before it writes the flags. In stock at 2/2/-1 nobody
does. Then look which one it is (`upd_marker` is 1 in `/sys/class/ubi/ubi0_0` or
`ubi0_1`) and copy the good one over it, here for a damaged copy 0:

```
cat /dev/ubi0_1 > /tmp/env && ubiupdatevol /dev/ubi0_0 /tmp/env
```

## Restoring bank 1 from the backup

From stock on bank 2, with the files copied to `/tmp` on the router and their
SHA-256 compared:

```
ubiupdatevol /dev/ubi0_2 --truncate
ubiupdatevol /dev/ubi0_2 /tmp/ubi0_2-boot1.bin
ubiupdatevol /dev/ubi0_4 --truncate
ubiupdatevol /dev/ubi0_4 /tmp/ubi0_4-rootfs1.bin
```

If `boot1` was resized, put `ubirsvol /dev/ubi0 -N boot1 -s 3682304` after its
truncate. The overlay can stay as it is.

## A dead WiFi chip: stock without its WiFi

### What happened on 2026-12-27

Our image froze at 17:48, in a full reset of the WiFi chip with the WED on (the
part of the hardware NAT for WiFi). The watchdog restarted the router and U-Boot
went to bank 2, as planned. But stock could not be reached until the owner
pulled the plug at 18:12. After that it was there at once.

- **Confirmed** (the kernel log of the last start, which was still in memory): stock's
  kernel ran, and hung in its WiFi driver. The chip did not answer. Every access to
  it, reads and writes alike, held the processor for 1.07 s. In this start the
  watchdog did not hit, and the router stood still for 12 minutes.
- **Confirmed** (the times of the cable's link): ten starts. The router started again
  about every 74 s. In four of the ten there was not even a link.
- **Not explained**: those four. In the others the link came 28 to 30 s after the start
  and went away 46 s later, but for the last one. The WiFi driver hung at about 45 s after the start (counted
  back from the watchdog), so it is not what kept the link away in the four.
- **Very likely**: the nine starts before the last one were stock, too, and ended the
  same way.
- **Confirmed**: these restarts did not bring the chip back, the power cut did.
  Stock's kernel writes the chip's reset line in every start. Nobody has seen
  whether the chip gets it.
- **A guess**: why the chip was dead. After the first freeze of this kind, at 14:47 on
  the same day, stock did come back by itself.

### The variable `extra`

U-Boot puts its variable `extra` at the end of the kernel's command line, for both
banks. With `extra=module_blacklist=mt_whnat` stock's kernel does not load `mt_whnat`,
the lowest part of its WiFi driver. `mt76` and `mt7915e` need it and stay out, too.
So nobody touches the chip, dead or not. Stock then has no WiFi, and all the rest.
Our images have no module of that name: their WiFi works with and without it.

`tools/try-image.sh` sets it with every image, together with the flags, and does not
restart when it was not saved. It does that for every image and not only for one
with the WED: why the chip was dead is a guess, and nobody has to decide beforehand
which image can do it. The price is that stock comes back without WiFi after every
trial, and that somebody has to take `extra` out in the end.

**Tried on the PC on 2026-12-27, and on the router on 2026-12-28** (Trial A). With a dead WiFi
chip: never. On the PC:

- Stock's own `fw_setenv` on a made-up flash: the four lines of step 5 change these
  four and nothing else, and `extra` can be deleted again. The router's saved
  environment has no `extra` of its own, and is 5 KB of 124 KB full.
- The plug pulled in the middle of each of the 121 writes of such a call: afterwards
  there is all of the old or all of the new, never a part. A call writes only one of
  the two copies, so the other one is whole. OpenWrt never starts without `extra`. The
  same when `extra` goes out, and when U-Boot saves the flags at the start of the
  trial and on the way back (484 cuts, each with a start of the router's own U-Boot
  after it).
- The real U-Boot starts from what is there afterwards. `extra` is at the end of the
  command line of our image, of the stock that comes back, and of every stock start
  after that. The line has at most 232 characters then. Both kernels take 1023.
- Stock's real kernel and its real root file system in QEMU, with and without it:
  LAN address, SSH, web server, the watchdog and `/var/run/boot_complete` come in both,
  and still run two minutes later. Only the four WiFi modules are missing
  (`mt_whnat`, `mt76`, `mt76_connac_lib`, `mt7915e`). `kmodloader` says "4 modules
  could not be probed" and goes on. There is no WiFi chip, no flash, no fibre and no
  telephone in QEMU, so this says nothing about those.
- Read in stock's files: it loads its Ethernet before `mt_whnat`, and none of its
  other modules uses anything of it. No script restarts the router because WiFi is
  missing. Of the compiled programs only those were tried that run in QEMU.

**The risk that is left**: `extra` can only be taken out in stock. If stock did not
come up with it at all, for a reason that QEMU does not show, a power cut would not
help, and no other way is proven. It is enough when SSH answers for a moment, long
before stock has finished: `fw_setenv extra`, then pull the plug. That is why Trial A
comes first, and why the tool asks for it.

A try with a net under it would be possible, but not with the images there are now
(flags tried on the PC with the router's own U-Boot, 2026-12-27). With the flags 2/2/1 and
`extra`, U-Boot starts stock once. If stock does not finish that start, the next one is
bank 1, **and every one after that, too** (1/-1/-1). `extra` does our image no harm. But
from there only an image that can write the environment leads back to stock. Since 2026-12-29
there is one, the release, but before the install it is not in your bank 1. A power cut during
that one start would end the same way. So Trial A is done without that net.

**It does not help**, or may not:

- when stock hangs before its watchdog runs. That comes 9 s after the kernel's start,
  and PCIe is set up before it. On 2026-12-27 the last start got through there,
- against whatever kept the link away in the four starts above. Nobody knows what it was.

So the rule stays, with `extra` as without it: **no answer over the cable for five
minutes, then pull the plug, wait half a minute, plug it in again.** `extra` stays set.

### Trial A: stock with `extra`, before any other try

**Passed on the author's router on 2026-12-28.** Stock came up with
`extra` by itself: 92 s after its start it answered, without the plug. No WiFi driver was
loaded, after ten minutes it was still up, its three WiFi settings files were the same,
and u-boot, art, boarddata and bank 2 were the same as in the backup. The owner looked at
the web page, the LAN sockets and the phone's list, and gave the go for the next step. One thing was
missing, by a race in stock's own start: the fibre status, see `notes/board-facts.md`,
"Fibre at the time". `tools/try-image.sh` starts that program again by itself.

Why this comes first: from now on every way back from an image is a start of stock
with `extra`, and until then that had only been seen on the PC. The way back without it
had worked on the router about eight times. So this start is tried alone first, on a healthy WiFi
chip and with nothing else changed. `tools/try-image.sh` stops before it writes anything
unless stock runs with `extra` now and came up by a restart, as Trial A leaves it, or you give it the word
`--stock-was-seen-with-extra`. That word is for a router on which Trial A has passed: this
one, not the author's.

**The owner has to know before step 2**: if stock did not come up with `extra` at all,
a power cut would not help. See "The risk that is left". Step 3 has the only way out.

Ready: the owner says yes to each step marked with **writes**, and is at the plug. Fibre
out, caps on. A computer on a LAN socket. A phone that knows the router's WiFi. **A login that
never asks for a password** (README, step 2): `timeout 10 $R 'cat /proc/uptime' </dev/null` has to
answer. The loops below cannot be told one, and the last of them is the only way out. All
commands run on the PC, in this repository's folder, in one shell and in this order. They
were tried on the PC with stock's own programs and a made-up router.

**0. Get ready.** Nothing happens on the router. The copies hold the WiFi passwords: they
stay below `backups/`, which git leaves alone. Whoever runs the steps in separate
shells puts this block into a file and reads it in (`.`) at the start of each. Do not start step 2
before step 1 has shown everything it has to.

```
R=backups/router/r D=backups/trial-a-$(date +%F)
mkdir -p "$D"; chmod 700 "$D"
keep_settings() {
	mkdir -p "$D/$1"
	for f in wireless mapagent mapcontroller; do $R "cat /etc/config/$f" >"$D/$1/$f"; done
	$R 'cd /etc/config && sha256sum wireless mapagent mapcontroller' >"$D/$1/sums"
	(cd "$D/$1" && sha256sum -c sums)
}
look() {
	$R 'grep -o "module_blacklist=[^ ]*" /proc/cmdline
	fw_printenv active_image new_image boot_try boot_try_max extra
	echo "WiFi modules: $(grep -cE "^(mt_whnat|mt76|mt76_connac_lib|mt7915e) " /proc/modules)"
	echo "marks: $(cd /etc; ls band0_calibrated band1_calibrated wifi_chip_type 2>/dev/null)"
	echo "log: $(cat /sys/module/pstore/parameters/backend)"' 2>&1
	tools/stock-wifi.sh 2>&1
}
wait_for_stock() {
	t=$(date +%s); sleep 20
	until timeout 10 $R 'u=$(cut -d. -f1 /proc/uptime)
	[ $u -lt 600 ] || { echo "up for $u s: this is still the old start"; exit 1; }
	[ -s /var/run/boot_complete ] && echo "up for $u s"'; do
		[ $(($(date +%s) - t)) -lt 300 ] || { echo "FIVE MINUTES ARE OVER"; break; }
		sleep 5
	done
}
```

**1. Stock as it is.** Only reads.

```
keep_settings before
look | tee "$D/before.txt"
```

Must be seen, or stop here:

- three times `OK`,
- `active_image=2`, `boot_try=-1`, `boot_try_max=-1`, and `new_image` 2 or -1. Then
  `"extra" not defined`, and no line with `module_blacklist`,
- `WiFi modules: 4`, `marks:` with nothing behind it (what that is: "If the power goes"
  below), `log: ramoops`. If it is something else, the tool cannot tell a power cut from a
  freeze,
- `Stock runs with its WiFi driver, and the chip answers`, `Its next start: with the WiFi
  driver`, `Nothing to do`,
- the phone is in the WiFi.

**`did NOT end by a restart` and `First keep the log`** come when the start before this
one ended by a freeze or by a short power cut, because its log is still in the memory. By itself
that is no fault, but step 2 would then not restart. Keep the log as the tool says, pull the plug,
wait half a minute, plug it in again, and do step 1 once more. It then says `The memory has
no log of the start before this one`, which is fine here.

**2. Stock without its WiFi driver. Writes** one variable, in one of the two copies of
U-Boot's environment, and UBI's table of volumes. Then stock restarts. Neither bank is
written.

```
tools/stock-wifi.sh off 2>&1 | tee "$D/off.txt"
wait_for_stock
```

Must be seen: `Restart. Stock should answer again`, no `STOP`. After about two minutes
`up for ... s`, and that is less than the time since the restart. `This is still the old
start` can come once or twice before that. When it still comes after five minutes, stock did
not restart: that is no case for step 3. Run `look` and stop.

- `NOT restarted`: the variable was not saved, or there is a log to be kept (step 1). Run
  `look` and stop.
- **The power goes** in this step: stock comes up, with `extra` or without. Run `look`. If
  it says "Cannot get UBI information": "If the power goes" below. If stock runs without its
  WiFi driver now, that start came from the power cut and does not count:
  `tools/stock-wifi.sh on`, `wait_for_stock`. Then again from step 1.

**3. Only when it says `FIVE MINUTES ARE OVER`.** Pull the plug, wait half a minute, plug it
in again, and run `wait_for_stock`. If stock is there now, go on with step 4 and write down
that it took the plug: then Trial A has **not** passed.

If the five minutes are over again: **pull the plug first, then start this, then plug in
again.** It **writes**, as soon as SSH answers for a moment. **Leave the plug alone** until it
says `extra is out`:

```
until timeout 10 $R 'for i in 0 1; do [ "$(cat /sys/class/ubi/ubi0_$i/upd_marker)" = 0 ] || { cat /dev/ubi0_$((1 - i)) >/tmp/env && ubiupdatevol /dev/ubi0_$i /tmp/env; }; done
	fw_setenv extra && sync && echo "extra is out"'; do sleep 1; done
```

The first line mends a copy of the environment that was cut short. Without it `fw_setenv`
would fail in every later start, if the router went down in the middle of a write once.
(Tried on the PC on 2026-12-28 with stock's programs, on a made-up flash.)

When it says `extra is out`: pull the plug, wait half a minute, plug it in again.

**4. Is all of stock there but the WiFi?** Only reads.

```
look | tee "$D/without.txt"
```

Must be seen:

- `module_blacklist=mt_whnat` as the first line, and again behind `extra=`,
- `active_image=2`, `boot_try=-1`, `boot_try_max=-1`,
- `WiFi modules: 0`, and `marks:` as in step 1,
- `The start before this one ended by a restart, as it should`, `Stock runs without its
  WiFi driver, as it was told to`, `Its next start: without the WiFi driver`,
- by hand: stock's web page opens and takes the login, every LAN socket works that did
  before, the phone sees neither network name.

**5. Ten minutes later**: does it stay up, and has stock left its WiFi settings alone while
there was no radio? Only reads. `mapagent` can change them (its program has functions for
that), and nobody knows whether it does.

```
sleep 600; $R 'cut -d. -f1 /proc/uptime'
keep_settings after
diff -rq "$D/before" "$D/after" && echo "the settings are the same"
$R dmesg >"$D/dmesg-without.txt"
```

Must be seen: more than 600, three times `OK`, `the settings are the same`. If they differ,
look at `diff -r` on the PC, and put the old ones back before WiFi comes on again. That
**writes** stock's settings:

```
for f in wireless mapagent mapcontroller; do $R "cat >/etc/config/$f" <"$D/before/$f"; done
keep_settings back
diff -r "$D/before" "$D/back" && echo "the old settings are back"
```

**Trial A has passed when all of this was seen, without the plug.** Write the date down, for
example in `backups/`. Now either leave `extra` set and go on to the next try, whose
tool sees it by itself as long as nobody pulls the plug, or do step 6.

**6. WiFi back. Writes** the same variable and restarts stock. `--chip-was-fine` is right
here only when nothing froze and nobody needed the plug since step 1.

```
tools/stock-wifi.sh on --chip-was-fine 2>&1 | tee "$D/on.txt"
wait_for_stock
look | tee "$D/end.txt"
keep_settings end
diff -rq "$D/before" "$D/end" && echo "the settings are the same"
```

Must be seen: the same as in step 1, and the phone is in the WiFi again with the old name
and password. If the five minutes are over: the plug, as above. `extra` is out then, so
stock starts with its WiFi. From here on `tools/try-image.sh` wants
`--stock-was-seen-with-extra`.

### Taking it out again

A restart does not bring a dead chip back. So `extra` stays until the power was cut.

**After a freeze, after a restart by the watchdog, or when in doubt:**

1. In stock, keep the log of our kernel, the next restart writes over it:
   `cat /sys/fs/pstore/console-ramoops-0`.
2. **Pull the plug with `extra` still set**, wait half a minute, plug it in again.
   Stock starts, without WiFi.
3. Now take `extra` out and restart stock. Its WiFi is back.

**When nothing froze since the plug was last pulled**: step 3 alone.

With the tool: `tools/stock-wifi.sh` looks and says which of the two it is.
`tools/stock-wifi.sh on` does step 3. It refuses when the start before did not end by
a restart (then the kernel's last line is not `reboot: Restarting system`), or when
the WiFi chip failed in it: when the log has one of the drivers' messages for that. While
such a log is in memory, `on` and `off` write the variable at most and do not restart:
they say how to keep the log, and that the plug comes after that.
(Tried on the PC with stock's programs: after a power cut, a restart and a freeze.)

**It knows only the log of the one start before**, and that can mislead it:

- After a very short power cut the log is still there, as on 2026-12-27. Then the tool
  asks for the plug once more. So wait half a minute, not ten seconds.
- An empty `/sys/fs/pstore` counts as a power cut. It is empty, too, when somebody has
  removed the files there. Leave them where they are.
- When the chip fails in a **running stock**, the log does not show it: once stock has
  started, it keeps such messages out of the console, and with it out of this memory
  (tried on the PC with stock's kernel). `dmesg` has them until the restart. The messages count for
  our own images and for the first part of stock's start.
- When stock was restarted once more after a freeze, the log is that of the later start,
  and looks good. The tool cannot see the freeze. It says so, and wants to hear from you
  that nothing failed since the plug was last pulled: `on --chip-was-fine`. When in
  doubt, pull the plug.

By hand, step 3 in stock:

```
[ -s /var/run/boot_complete ] && fw_setenv extra
sync; [ "$(fw_printenv -n active_image)/$(fw_printenv -n boot_try)/$(fw_printenv -n extra 2>/dev/null)" = 2/-1/ ] && reboot
```

If `extra` went out too early and stock hangs: pull the plug, wait half a minute,
plug it in again. Stock then starts with its WiFi.

**If the power goes** while `extra` is written, U-Boot takes the other copy of the
environment, with the values from before, and stock starts either way. But stock's
`fw_printenv` can then say "Cannot get UBI information", because UBI lets nobody read
the copy that was cut short, and `fw_setenv` does not work either. This copies the
good one over it, in stock (tried on the PC with stock's programs, for both copies):

```
for i in 0 1; do
	[ "$(cat /sys/class/ubi/ubi0_$i/upd_marker)" = 0 ] ||
		{ cat /dev/ubi0_$((1 - i)) > /tmp/env && ubiupdatevol /dev/ubi0_$i /tmp/env; }
done
```

**Then look for three marks, before WiFi comes on again.** While stock cannot read the
environment, one of its start scripts (`ecnt_wifi_eeprom`) does not find `netmode` there,
takes the router for one in the factory, and writes these files. They stay:

```
grep . /etc/band0_calibrated /etc/band1_calibrated /etc/wifi_chip_type
```

- **Confirmed**: on 2026-12-27 stock's driver found neither `wifi_chip_type` nor
  `band1_calibrated` (its own messages in the log of that start). It then took
  `mt7916_eeprom.bin`, the file with this router's own calibration. So without the marks
  all is well.
- **Tried** on the PC with stock's own script and shell, and a made-up chip: with a good
  environment it leaves no marks. With one it cannot read it leaves 0, 1 and `EPAELNA`
  when the calibration was found in `art`, and 0, 0 and `EPAELNA` when it was not.
- **Read** in stock's `mt76.ko`, not run: with 1 in `band1_calibrated` the driver takes the
  same file as without marks. With 0 and `EPAELNA` it takes a general file and not this
  router's.
- **A guess**: a wrong file means weak or bad WiFi, and no lasting harm.

When the marks are there and `fw_printenv -n netmode` answers again, remove them: that is
how the router was on 2026-12-27. It is a write, so ask the owner. Tried on the PC only.

```
fw_printenv -n netmode && rm -f /etc/band0_calibrated /etc/band1_calibrated /etc/wifi_chip_type
```

### To keep stock's WiFi off on purpose

`tools/stock-wifi.sh off` sets `extra` and restarts stock. For the time of the tests
that is the better way:

| | `extra` | Stock's own setting (`disabled`, or `wifi down`) |
|---|---|---|
| The driver | is not loaded, the chip is not started | is loaded and starts the chip in every start |
| A dead chip | should do no harm (not tried on the router) | hangs stock |
| Where it is saved | in U-Boot's environment. `try-image.sh` sets it anyway | in stock's settings. `wifi down` is saved nowhere |
| To change it | needs a restart | works at once |
| Our image | not touched, its WiFi has its own setting | not touched |

**Take `extra` out before a factory reset or an upgrade of stock.** Neither brings WiFi
back, because nothing in stock touches `extra` (read in its scripts, not tried). Only a
shell can take it out, and after a reset or an upgrade the login may be another one (a
guess, not checked). Then the WiFi would stay off for good.

What else to know: the web page and the WiFi button of stock have nothing to switch
on then. For everyday use
stock's own setting is the right one, because everybody finds it. A guess: the chip
sends nothing without its driver. Look with a phone whether the names are gone.

## What we may not be able to recover from

No recovery without the fallback is proven on this board. Two leads, neither
tried: BL2 has the text "Press x to update firmware", which may be a way in over
serial, and `fw_setenv bootdelay 3` should give a U-Boot prompt there. The
serial header has not been found.

- **Our driver writes the flash so that only it can read it back**: the environment and
  UBI's table of the volumes are written all the time. Bank 2 and `art` are not, but
  without the table nobody finds them. So prove with one block first that stock can
  read it.
- **Both banks overwritten with broken firmware**: U-Boot restarts in a loop.
- **Bank 2 not whole when the router restarts**: U-Boot goes there and does not come
  back to bank 1. See "When bank 2 is not whole".
- **Boot flags that do not match** (`boot_try=0`, `active_image` and `new_image`
  different): U-Boot stops.
- **`mtd0` damaged** (U-Boot and the ARM trusted firmware): the router does not
  start at all. **Never write mtd0.**
- **`art` overwritten**: the calibration of WiFi and probably of the fibre
  optics is lost, unless the backup can be written back. **Never write `art` or
  `boarddata`.**
- **The whole UBI formatted**: takes both banks, `art` and the environment with
  it. OpenWrt has helpers that do this when they cannot attach the UBI
  (`nand_attach_ubi` in `nand.sh`, reached from `nand_do_upgrade` and from
  `mtd_get_mac_uci_config_ubi`). **Never use them on this board.**

## Safety rules in short

1. Bank 2 keeps the working stock firmware. Never overwrite it.
2. Never write `u-boot` (mtd0), `art` or `boarddata`.
3. First start of a new firmware on bank 1 always with `active_image=1`,
   `new_image=1` and `boot_try=1`, read back before the power is pulled. All three
   together, never one alone.
4. The published images write their own bank, the settings and the boot flags, and stay. A
   restart does not bring stock back, `boot-guard stock` does. An image of your own that may
   write needs the owner's word, and `tests/flash-vm.py` has to pass on exactly this one.
5. Fibre unplugged, dust cap on.
6. Ask the owner before every write, every restart, and before starting our own
   firmware.
7. No image starts before Trial A has passed, and none without
   `extra=module_blacklist=mt_whnat`.
8. After a freeze: keep the log, then pull the plug for half a minute, and only then take
   `extra` out. And take it out before a factory reset or an upgrade of stock.
9. `rest_sums` before every restart from an image that may write. When a sum is wrong:
   no restart and no plug, but `boot-guard keep`, and then see "When bank 2 is not whole".
10. When nothing answers for five minutes after a restart: pull the plug for half a
   minute.
