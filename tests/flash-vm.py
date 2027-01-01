#!/usr/bin/env python3
"""Writes the flash of a virtual MT41P in every way we have, and pulls its plug
while it does. OpenWrt's real programs, UBI, UBIFS and pstore run there, see
tests/vm/vm.py; the NAND chip, the network and U-Boot are made up.

  tests/flash-vm.py --rootfs <rootfs.squashfs> --itb <boot.itb> --zimage <kernel>
      --qemu <qemu-system-arm> --fwtool <fwtool> --uboot <copy of the U-Boot
      partition> [--fw-printenv <for ARM, when the image has none>] [--work <dir>] [--jobs 4] [<story>...]
  stories: first readonly noway stuck write wrong gone misread held opened hands scrub
      numbers noanswer envreads random whole block full lost settings upgrade cuts twice
      first_cuts mend_cuts crash slot page env stock lockout hang healthy cost

The kernel comes from tests/vm/kernel.sh. Needs ubinize, mksquashfs, fdtput, gjs,
python-unicorn and about 3 GB in /dev/shm. Without a story: all of them, more than an hour. SLOW=3
in the environment waits longer, for a PC that has other work."""
import argparse, collections, concurrent.futures, hashlib, os, pathlib, random, re, shutil, subprocess, sys, tempfile, time, traceback
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent / "vm"))
import vm

TABLE = vm.model.TABLE

failed = False
# waits until the guard has made up its mind
READY = "while boot-guard state | grep watch=1 >/dev/null; do sleep 1; done\n"
MORE = "ubimkvol /dev/ubi0 -N rootfs_data -s 128MiB >/dev/null; echo JOB $?\n"
# cron takes this file away soon after a start, and sysupgrade stumbles over that
UPGRADE = f"{READY}while [ -e /etc/crontabs/cron.update ]; do sleep 1; done\nhead -c %d /dev/vdc >/tmp/fw.bin\nsysupgrade %s /tmp/fw.bin\necho JOB sysupgrade said $?\n"
WORKS = "this start works: OpenWrt stays"
UP = "while ! pidof uhttpd >/dev/null; do sleep 1; done; sleep 3\n"
WRITE_TEST = (vm.TOP / "tools/write-test.sh").read_text()
CHIP = "/sys/module/simnand/parameters"
SAYS = " 2>&1 | sed 's/^/JOB /'\n"
# the web UI's firmware page asks through the router's own rpcd
SLOT = ("slot() { ubus call g2425g.slot \"$@\" | tr -d '\\n\\t ' | sed 's/^/JOB /'; echo; }\n"
        "while ! ubus list | grep g2425g.slot >/dev/null; do sleep 1; done\n")


def flags(active, new, tries):
    return f"printf 'active_image {active}\\nnew_image {new}\\nboot_try {tries}\\n' | fw_setenv -s -\n"


CHOOSE = flags(1, 1, 1)
LOSE = "head -c 126976 /dev/zero | ubiupdatevol /dev/ubi0_%d -s 126976 -\n"


def is_(router, what, found, wanted):
    global failed
    try:
        good = found == wanted if not callable(wanted) else wanted(found)
    except IndexError:      # a line is missing: did a message of the kernel cut it in two?
        good = False
        print(f"      {router.name}: lines with a JOB in the middle, and the last ones:\n" + "\n".join(
            [l for l in router.log if re.search(r".JOB|^JOB.*\[ *\d+\.\d+\]", l)] + router.log[-25:]), flush=True)
    print(f"{'ok   ' if good else 'FAIL '} {router.name}: {what}: {found}" + ("" if good or callable(wanted) else f", wanted {wanted}"), flush=True)
    failed |= not good
    return good


def untouched(r):
    """bank 2 and the rest that is not ours"""
    now = {v: r.volumes.get(v) for v in r.first if v not in ("env1", "env2", "boot1", "rootfs1")}
    return is_(r, "bank 2, art and the others", "as before" if now == {v: r.first[v] for v in now} else now, "as before")


def bank1(r):
    """what is in bank 1: old, new, or neither"""
    for name in "old", "new", "notools":
        if all(r.volumes[v][2] == r.sums[name][v] for v in ("boot1", "rootfs1")):
            return name
    return "half written"


def new_router(t, name, volume=True, flags=(1, 1, 1), bank1="old"):
    r = vm.Router(t, name, flags, bank1=bank1)
    r.uboot(look=True)
    r.first = dict(r.volumes)
    r.sums = {}
    for image in "old", "new", "notools":
        r.sums[image] = {}
        for v, data in ("boot1", t.kernel[image].read_bytes()), ("rootfs1", t.root[image].read_bytes()):
            r.sums[image][v] = hashlib.sha256(data.ljust(r.volumes[v][1], b"\xff")).hexdigest()[:16]
    if volume:
        r.uboot(job=MORE)
        assert r.volumes["rootfs_data"][0] == 11, r.volumes
    return r


def start(r, job="", wanted=WORKS, bank="1", **kw):
    """U-Boot, then OpenWrt until it says <wanted>"""
    got = r.uboot()
    if got != bank:
        is_(r, "the bank U-Boot starts", got, bank)
        return None
    if bank == "1":
        r.openwrt(job=job, **kw)
        return r.wait(wanted) if wanted else None


def job(r, limit=300):
    """what the job says, line by line, until the router restarts"""
    r.wait(None, limit)
    return [line[4:] for line in r.log if line.startswith("JOB ")]


SETTINGS = "echo JOB overlay $(awk '$2 == \"/overlay\" { print $3 }' /proc/mounts) name $(uci get system.@system[0].hostname) version $(cat /vm/version)\n"
NAME = "uci set system.@system[0].hostname=%s; uci commit system; sync\n"


RAM = "The settings of this start are in RAM: what is changed now is gone at the next one."


def story_first(t):
    """an image put there from stock, and no volume for the settings yet"""
    r = new_router(t, "first", volume=False)
    start(r, READY + SETTINGS + "boot-guard state | sed 's/^/JOB /'; boot-guard status | sed 's/^/JOB /'; reboot\n")
    is_(r, "flags before the first start", r.flags, "1/1/0")
    said = job(r)
    is_(r, "settings in RAM", said[0], "overlay name OpenWrt version old")
    is_(r, "state", " ".join(said[1:11]), "flash=rw flags=rw next=1 ever=0 known=1 crashes=0 watch=0 limit=200 stock=1 settings=ram")
    is_(r, "status", said[11:], [RAM, "OpenWrt works and stays. If a start fails, stock comes back."])
    is_(r, "a restart starts it again", r.uboot(), "1")
    is_(r, "the image is known now", r.mark, lambda m: m.endswith(":0") and len(m) == 10)
    untouched(r)
    r.power_off()
    is_(r, "power lost before it is judged: next bank", r.uboot(), "2")
    is_(r, "flags then", r.flags, "2/-1/-1")
    return r


def story_readonly(t):
    """an image that cannot write the flash, as today"""
    for volume in False, True:
        r = new_router(t, f"readonly{'-volume' if volume else ''}", volume=volume, bank1="notools")
        r.uboot()
        r.openwrt(ro=True, job="while ! pidof uhttpd >/dev/null; do sleep 1; done; sleep 5; touch /etc/x && echo JOB root can be written\n"
                  "boot-guard state | grep -v remaining | sed 's/^/JOB /'; boot-guard status | sed 's/^/JOB /'\n")
        r.wait("restarting into the stock firmware")
        said = job(r)
        is_(r, "root", said[:1], ["root can be written"])
        is_(r, "state", " ".join(said[1:]), lambda s: s.startswith("flash=ro flags=ro next=2 ever=1 watch=1 limit=200 stock=1 settings=ram Stock comes back 200 s after the start"))
        is_(r, "next bank", r.uboot(), "2")
        untouched(r)
    r.uboot(job=CHOOSE)
    r.uboot()
    r.openwrt(ro=True, job=UP + "boot-guard keep\n" + WRITE_TEST + "read_volumes" + SAYS + "rest_sums" + SAYS + "read_test" + SAYS + "reboot\n")
    said = job(r, 600)
    is_(r, "read_volumes", said[:1], ["good: a clean start, 0 lines about bits that were corrected"])
    is_(r, "read_test", said[8:], lambda s: len(s) == 3 and s[0].endswith(": 0 0 before, 0 0 after") and int(s[1].split()[0]) > 3000 and s[2] in [f"{n} blocks do not begin with UBI's header, 3 are bad" for n in range(4)])
    is_(r, "rest_sums", [s.split()[0] for s in said[1:8]], ["boot2", "rootfs2", "art", "boarddata", "mtd0", "bad", "environment"])

    def sums(harm):
        r.uboot(look=True, job=harm + WRITE_TEST + "rest_sums" + SAYS)
        return [l[4:] for l in r.log if l.startswith("JOB ")]
    is_(r, "rest_sums with fw_printenv, after other boot flags", sums(flags(2, 2, -1)) == said[1:8], True)
    is_(r, "rest_sums after another variable has changed", [a.split()[0] for a, b in zip(sums("echo x 1 | fw_setenv -s -\n"), said[1:8]) if a != b], ["environment"])
    is_(r, "rest_sums with both copies lost", sums(LOSE % 0 + LOSE % 1)[-1:], ["environment CANNOT BE READ"])
    r.close()

    # boot-guard's library got lost
    r = new_router(t, "readonly-nolib", volume=False, bank1="nolib")
    r.uboot()
    r.openwrt(ro=True, job=UP + "touch /etc/x && echo JOB root can be written\nboot-guard status 2>/dev/null | sed 's/^/JOB /'\n")
    is_(r, "without mt41p-bank.sh it restarts", bool(r.wait("restarting, nobody can tell into which firmware")), True)
    is_(r, "and before that", job(r), lambda s: s[:1] == ["root can be written"] and s[1].endswith(". Nobody can tell which firmware starts next: the boot flags cannot be read."))
    is_(r, "next bank", r.uboot(), "2")
    return r


def story_noway(t):
    """stock has set boot_try=-1 after OpenWrt was chosen: U-Boot starts it for
    ever. An image with fw_setenv mends that at once, one without says so"""
    r = new_router(t, "noway", flags=(1, 1, -1))
    start(r, wanted=None)
    is_(r, "flags after U-Boot", r.flags, "1/1/-1")
    r.wait("the boot flags were 1/1/-1, now 1/1/0: done", client=False)
    r.power_off()
    is_(r, "then the plug is pulled: next bank", f"{r.uboot()} {r.flags}", "2 2/-1/-1")
    r.close()

    r = new_router(t, "noway-ro", flags=(1, 1, -1), bank1="notools", volume=False)
    for what, harm in ("boot_try -1", ""), ("both copies lost", LOSE % 0 + LOSE % 1):
        r.uboot(look=True, job=harm)
        r.openwrt(ro=True, job=UP + SLOT + "boot-guard state | grep -E 'next|ever'" + SAYS + "boot-guard status" + SAYS + "slot status\nslot keep '{\"dry_run\":false}'\n"
                  "slot revert\nslot revert '{\"dry_run\":false}'\nboot-guard stock" + SAYS)
        is_(r, f"{what}, a read-only image: it does not promise stock", bool(r.wait("restarting, but OpenWrt starts again")), True)
        said = job(r)
        is_(r, "state", said[:2], ["next=1", "ever=1"])
        is_(r, "status", said[2], lambda s: s.startswith("The router restarts 200 s after the start") and s.endswith("Every start is OpenWrt, and this image cannot change that."))
        is_(r, "the web page", said[3], lambda s: '"state":"unknown"' in s and '"armed":true' in s and '"next_slot":"B"' in s and '"next_active":1' in s)
        is_(r, "keep and revert there", [s.split(",")[0] for s in said[4:7]] + [s.count("EverystartisOpenWrt") for s in said[4:7]] + [s.endswith('"rebooting":false}') for s in said[5:7]],
            ['{"ok":false'] * 3 + [1] * 3 + [True] * 2)
        is_(r, "boot-guard stock", said[7:], ["This image cannot write the boot flags. Every start is OpenWrt, and this image cannot change that. So it was not restarted."])
    return r


def story_stuck(t):
    """the write tests use boot1, so the next start has to be stock, whatever U-Boot
    finds. They refuse when it is not"""
    for name, was, harm, why in (
            ("minus", (1, 1, -1), "", "the next start would not be stock"), ("lost", (1, -1, -1), "", "the next start would not be stock"),
            ("both", (1, 1, 1), LOSE % 0 + LOSE % 1, "the next start would not be stock"),
            ("older", (1, 1, 1), LOSE % 0, "copy 1 of the U-Boot environment is damaged"), ("newer", (1, 1, 1), LOSE % 1, "the next start would not be stock"),
            ("behind", (1, 1, 1), flags(1, 1, -1) + flags(1, 1, 0), "of the U-Boot environment does not lead to stock")):
        r = new_router(t, f"stuck-{name}", flags=was, bank1="notools", volume=False)
        r.uboot()
        r.uboot(look=True, job=harm)
        r.openwrt(job=UP + "boot-guard keep\n" + WRITE_TEST + f"sleep 3; o=$(cat {CHIP}/ops); write_test_block" + SAYS + "write_test_block same" + SAYS + "write_test" + SAYS +
                  f"echo JOB wrote $(($(cat {CHIP}/ops) - o)); reboot\n")
        said = job(r)
        is_(r, "the tests refuse", said[:3], lambda s: len(s) == 3 and all(why in l for l in s))
        is_(r, "and write nothing", said[3:], ["wrote 0"])
        r.uboot(look=True)
        is_(r, "bank 1", bank1(r), "notools")
        r.close()


def story_write(t):
    """the first images that write, on the router too: they leave the boot flags
    alone, and boot1 is not needed any more once one runs"""
    r = new_router(t, "write", volume=False, bank1="notools")
    for test, read in (("write_test_block same", "write_test_read_block"), ("write_test_block", "write_test_read_block"),
                       ("write_test", "write_test_read")):
        r.uboot(job=CHOOSE)
        r.uboot()
        env = [r.volumes[v] for v in ("env1", "env2")]
        r.openwrt(job=UP + "boot-guard state | grep ^fl | xargs | sed 's/^/JOB /'\n" + SLOT.replace("JOB ", "KEEP ") + "slot keep '{\"dry_run\":false}'\n" + WRITE_TEST +
                  f"sleep 5; o=$(cat {CHIP}/ops); echo START wrote $o; {test} >/tmp/said; sed 1q /tmp/said" + SAYS +
                  f"sleep 5; echo JOB $(($(cat {CHIP}/ops) - o)); sed 1d /tmp/said" + SAYS + "reboot\n")
        said = job(r)
        is_(r, "boot-guard makes no use of the flash", said[0], "flash=rw flags=ro")
        is_(r, "and the web page says why", [l for l in r.log if l.startswith("KEEP ")], lambda s: len(s) == 1 and "Thisimagecannotwritethebootflags,sothebootflagsstayastheyare." in s[0])
        is_(r, "without any test", [l for l in r.log if l.startswith("START ")], ["START wrote 0"])
        is_(r, test, said[1], lambda s: s.startswith("good: "))
        # 64 pages of the block, the old one erased and its first page written
        is_(r, "writes and erases", int(said[2]), 65 if "block" in test else lambda n: n > 5 * 29 * 65)
        is_(r, "says about boot1", said[3:], [] if "block" in test else ["boot1 holds again what it held before"])
        r.uboot(look=True)
        is_(r, "environment as before", [r.volumes[v] for v in ("env1", "env2")] == env, True)
        is_(r, "the bank U-Boot starts", r.uboot(), "2")
        r.uboot(look=True, job=WRITE_TEST + f"echo VM read $({read})\n")
        is_(r, "boot1, read by somebody else", [l for l in r.log if "VM read" in l], ["VM read " + said[1][6:]])
        untouched(r)
        is_(r, "bank 1", bank1(r), "half written" if test == "write_test_block" else "notools")
        if test != "write_test_block":
            r.uboot(job=CHOOSE)
            start(r, UP + "echo JOB up; reboot\n", None)
            is_(r, "OpenWrt chosen again, without writing boot1", job(r), ["up"])
        else:
            c = r.copy("write-again")
            c.uboot(look=True, job=f"head -c {t.kernel['notools'].stat().st_size} /dev/vdc | ubiupdatevol /dev/ubi0_2 -s {t.kernel['notools'].stat().st_size} -\n", disk=t.kernel["notools"])
            is_(c, "boot1 written again: bank 1", bank1(c), "notools")
            r.close()
            r = c
    return r


ERROR = "UBI has found an error on the flash (dmesg | grep 'ubi0 error') and writes nothing any more until the next restart: what is changed now is not saved."


def story_gone(t):
    """UBI finds a wrong write in an image that works and becomes read-only. What is
    said then has to be what U-Boot does"""
    r = new_router(t, "gone")
    start(r, READY + SLOT + f"echo 1 >{CHIP}/wrong; echo x >/root/x; sync; sleep 40; echo 0 >{CHIP}/wrong\necho JOB ro_mode $(cat /sys/class/ubi/ubi0/ro_mode)\n"
          "boot-guard state | grep -E 'fla|next|ever' | xargs" + SAYS + "boot-guard status" + SAYS + "slot status\nslot keep '{\"dry_run\":false}'\nslot revert\nslot revert '{\"dry_run\":false}'\n"
          "for c in 'stock later' stock keep; do echo $(boot-guard $c 2>&1)" + SAYS + "done; reboot\n", None)
    said = job(r)
    is_(r, "UBI", said[0], "ro_mode 1")
    is_(r, "state", said[1], "flash=error flags=ro next=1 ever=0")
    is_(r, "status", said[2:4], lambda s: s[0] == ERROR and s[1].startswith("OpenWrt stays until the next restart. The next start is OpenWrt. Pull the plug"))
    said = said[1:]
    is_(r, "the web page", said[3], lambda s: '"state":"unknown"' in s and '"next_slot":"B"' in s and '"armed":false' in s and ERROR.replace(" ", "") in s)
    is_(r, "keep and revert there", [s.split(",")[0] for s in said[4:7]] + [s.count("ThenextstartisOpenWrt") for s in said[4:7]], ['{"ok":false'] * 3 + [1] * 3)
    is_(r, "boot-guard stock, twice", said[7:9], lambda s: len(s) == 2 and all(l.startswith("UBI writes nothing to the flash any more until the next restart, so the boot flags cannot be written. The next start is OpenWrt.") for l in s))
    is_(r, "boot-guard keep", said[9:], ["OpenWrt stays until the next restart."])
    said = start(r, READY + "boot-guard state | grep -E 'flash|next' | xargs" + SAYS + "boot-guard stock 2>&1 | while read -r l; do echo JOB $l; done\n") and job(r)
    is_(r, "after the restart it can be written again, and it says that it restarts", said, lambda s: s[0] == "flash=rw next=1" and s[-1].startswith("Restarting into the stock firmware."))
    is_(r, "and stock is within reach", r.uboot(), "2")
    untouched(r)
    return r


def story_wrong(t):
    """our driver writes one bit of every page wrong and says nothing. That must
    end at the first page: UBI becomes read-only, and stock comes back"""
    ON = f"echo 1 >{CHIP}/wrong\n"

    def stopped(r, what, bank="2"):
        """the plug is pulled, and U-Boot and stock follow, with a good driver"""
        said = [l for l in r.log if "self-check failed" in l] or ["nothing"]
        is_(r, f"{what}: UBI says", said[0], lambda s: s != "nothing")
        r.power_off()
        is_(r, f"{what}: next bank", r.uboot(), bank)
        untouched(r)

    # from the first write of the start on, with an empty volume for the settings
    r = new_router(t, "wrong")
    start(r, UP + SETTINGS + "echo JOB $(cat /sys/class/ubi/ubi0/ro_mode); echo b >/proc/sysrq-trigger\n", None, more="simnand.wrong=1")
    is_(r, "a start, then the settings are in RAM", job(r), ["overlay name OpenWrt version old", "1"])
    stopped(r, "a start")
    r.close()

    for test in "write_test_block", "write_test":
        r = new_router(t, f"wrong-{test}", bank1="notools", volume=False)
        r.uboot()
        r.openwrt(job=UP + WRITE_TEST + ON + f"{test} 2>&1 | sed 's/^/JOB /'\necho b >/proc/sysrq-trigger\n")
        is_(r, test, [s for s in job(r) if s.startswith("good")], [])
        stopped(r, test)
        r.close()

    # the flags cannot be written then, so everything stays as it was
    r = new_router(t, "wrong-upgrade", volume=False)
    start(r, READY + ON + UPGRADE.replace(READY, "") % (t.upgrade.stat().st_size, "-v -n"), "self-check failed")
    stopped(r, "an upgrade", "1")
    is_(r, "bank 1", bank1(r), "old")
    return r


def newest(r, vol, part):
    """the block on the chip that holds this part of a volume, and was written last"""
    return max((h[2], n) for n, h in r.headers().items() if h[:2] == (vol, part))[1]


def foreign(r):
    """a sum of each block on the chip that is not ours: bank 2, art and the others"""
    numbers = {n for n, (v, _) in enumerate(vm.VOLUMES) if v not in ("env1", "env2", "boot1", "rootfs1")}
    return r.raw([n for n, h in r.headers().items() if h[0] in numbers])


def stays(r, was, what="blocks of bank 2, art and the others that were changed or erased"):
    now = r.raw(was)
    return is_(r, what, [n for n in was if now[n] != was[n]][:20], [])


def real(r, wanted):
    """one start of the router's real U-Boot"""
    got = r.real()
    return is_(r, "the router's real U-Boot starts bank", got["bank"] + ("" if got["bank"] in "12" else ": " + got["text"][-300:]), wanted)


def known(t, name, bank1="old"):
    """a router whose image has worked before, with settings in the volume. U-Boot has
    just been there, and has taken the try"""
    r = new_router(t, name, bank1=bank1)
    r.uboot()
    r.openwrt(job=NAME % "mine" + "echo mine >/etc/mine; rm /etc/banner\n" + READY + "sync; reboot\n")
    r.wait(None)
    r.uboot(job=CHOOSE)
    r.uboot()
    return r


def missed(r):
    """The block that was written last looks empty once: copy 2 of the volume table,
    because U-Boot saves its flags just before it starts our kernel"""
    n = newest(r, TABLE, 1)
    return f"simnand.rules=1:{n}:{n}:0:0:0:1"


HELD = "NOT CLEAN in \\d+ points: nothing is written until the next start"
ODD = "Something on the flash was odd at this start (dmesg | grep 'not clean'), so nothing is written until the next one, the boot flags neither."


def story_misread(t):
    """The flash is read wrong while our UBI attaches, and what is in it is all right.
    UBI then used to erase what it had not seen, or to write the volume table again with
    a number that was taken, and nothing started any more. Now such a start writes
    nothing at all, and the one after it is stock"""
    base = known(t, "misread")
    plain = new_router(t, "misread-plain", bank1="notools", volume=False)
    plain.uboot()

    def lies(r, vol):
        b = r.blocks(vol)
        return b[0], b[-1]

    def looks_free(r):
        """rootfs2's last block looks free, and is the one UBI takes next: of all free ones
        it has been erased most often, but for one that has too often"""
        n = r.blocks(5)[-1]
        r.worn(n, 4000)
        r.worn(4000, 9000)
        return n, n

    def last(vol, part):
        return lambda r: (newest(r, vol, part),) * 2

    def free(r):
        return 3500, 3500

    boot2, root2, whole = lambda r: lies(r, 3), lambda r: lies(r, 5), lambda r: (8, 4095)
    few = lambda r: (lies(r, 5)[0] + 20, lies(r, 5)[0] + 22)
    # how a case ends: held (nothing is written, and the next start is stock), no way back
    # (held, and bank 2 reads as broken from the chip itself, too: boot-guard lets UBI
    # write our own volumes all the same), panic, clean, passed over (UBI takes the next
    # free block), stopped (UBI becomes read-only). ro and ro-clean: a read-only image
    ends = {"held": (2, "overlay name mine", "2"), "no way back": (0, "overlay name mine", "1"), "clean": (0, "overlay ubifs name mine", "1"), "passed over": (0, "overlay ubifs name mine", "1"),
            "stopped": (1, "overlay name OpenWrt", "2"), "ro": (1, "overlay name OpenWrt", "2"), "ro-clean": (1, "overlay name OpenWrt", "2"), "panic": (None, None, "2")}
    # what is read how: the kinds of tests/vm/simnand.c, first and last page, after how
    # many reads, how often (0: for good). UBI tries four times when there is an error
    cases = [("table2-empty", base, last(TABLE, 1), "1:%d:%d:0:0:0:1", "held"), ("table2-second-empty", base, last(TABLE, 1), "1:%d:%d:1:1:0:1", "held"),
             ("table2-second-error", base, last(TABLE, 1), "2:%d:%d:1:1:0:4", "held"), ("table2-nonsense", base, last(TABLE, 1), "11:%d:%d:0:0:0:1", "held"),
             ("table2-stale", base, last(TABLE, 1), "3:%d:%d:1:1:0:1", "held"), ("table2-one-bit", base, last(TABLE, 1), "7:%d:%d:2:2:0:1", "held"),
             ("table1-empty", base, last(TABLE, 0), "1:%d:%d:0:0:0:1", "held"), ("env1-empty", base, last(0, 0), "1:%d:%d:0:0:0:1", "held"),
             ("env2-error", base, last(1, 0), "2:%d:%d:1:1:0:4", "held"), ("table2-plain", plain, last(TABLE, 1), "1:%d:%d:1:1:0:1", "held"),
             ("boot2-once", base, boot2, "1:%d:%d:0:0:0:29", "held"), ("boot2-error", base, boot2, "2:%d:%d:0:1:0:0", "no way back"),
             ("rootfs2-always", base, root2, "1:%d:%d:0:63:0:0", "no way back"), ("few-behind", base, few, "2:%d:%d:1:63:0:0", "no way back"),
             ("few-plain", plain, few, "2:%d:%d:0:1:0:0", "held"), ("one-free-block", base, free, "2:%d:%d:0:1:0:0", "held"),
             ("everything", base, whole, "1:%d:%d:0:63:0:0", "panic"), ("everything-once", base, whole, "1:%d:%d:0:0:0:4085", "panic"),
             ("corrected-bits", base, whole, "5:%d:%d:0:1:0:900", "clean"),
             # the first page of the settings: at the first look at them, and at the second
             ("settings-1", base, last(11, 0), "11:%d:%d:2:2:0:1", "clean"), ("settings-2", base, last(11, 0), "11:%d:%d:2:2:1:1", "clean"),
             ("looks-free", base, looks_free, "1:%d:%d:1:1:0:0", "passed over"), ("looks-free-a-while", base, looks_free, "1:%d:%d:1:1:0:2", "stopped"),
             ("looks-free-behind", base, looks_free, "1:%d:%d:1:63:0:0", "passed over"),
             ("readonly", plain, last(TABLE, 1), "1:%d:%d:0:0:0:1", "ro"), ("readonly-few", plain, few, "2:%d:%d:0:1:0:0", "ro"), ("readonly-fine", plain, lambda r: (1, 1), "1:%d:%d:0:0:0:1", "ro-clean")]

    def one(case):
        global failed
        name, of, place, rule, wanted = case
        r = of.copy(f"misread-{name}")
        try:
            a, b = place(r)
            was, others = r.raw(range(8, 4096)), foreign(r)
            ro, (mode, runs, then) = wanted.startswith("ro"), ends[wanted]
            if of is plain:
                runs = "overlay name OpenWrt"
            t0 = time.time()
            r.openwrt(ro=ro, more=f"simnand.rules={rule % (a, b)}", job=UP + SETTINGS + WRITE_TEST + "read_volumes | head -n 1" + SAYS +
                      ("" if of is plain or wanted == "held" else READY + "head -c 9000000 /dev/urandom >/root/x; sync\n") +
                      f"echo JOB ro_mode $(cat /sys/class/ubi/ubi0/ro_mode), writes and erases $(cat {CHIP}/ops), read wrong $(cat {CHIP}/hits); sleep 1; echo b >/proc/sysrq-trigger\n")
            said = job(r, 600)
            # the one that reads as empty behind its header, too, is found by the chip
            is_(r, "no assertion failed, and nothing went into a page twice", [l for l in r.log if "assert failed" in l or "written twice" in l and name != "looks-free-behind"], [])
            if wanted == "panic":
                is_(r, "UBI does not attach, and", [w for w in ("Unable to mount root fs", "JOB ") if any(w in l for l in r.log)], ["Unable to mount root fs"])
                is_(r, "a restart by itself, after", f"{time.time() - t0:.0f} s", lambda s: int(s.split()[0]) < 60 * vm.SLOW)
            else:
                clean = wanted not in ("held", "no way back", "ro")
                is_(r, "UBI says", [re.sub(r".*ubi0\S*( error: \S+)?:? ", "", l)[:90] for l in r.log if re.search("ubi0.*(clean start|NOT CLEAN)", l)], lambda s: len(s) == 1 and s[0].startswith("a clean start" if clean else "a NOT CLEAN" if ro else "NOT CLEAN"))
                # with no way back it depends on when boot-guard has read bank 2: before the settings are mounted, or after
                is_(r, "OpenWrt runs, with the settings that were saved", said[0].replace("ubifs " if wanted == "no way back" else "\0", ""), runs + " version " + ("old" if of is base else "notools"))
                is_(r, "the check in tools/write-test.sh", said[1], lambda s: s.startswith("good: " if clean else "STOP: "))
                is_(r, "UBI is", said[2].split(",")[0], f"ro_mode {mode}")
                is_(r, "and", said[2], lambda s: ("writes and erases 0," in s) == (mode != 0) and ("read wrong 0" in s) == (wanted == "ro-clean"))
            if wanted in ("held", "panic", "ro", "ro-clean"):
                stays(r, was, "blocks anywhere on the chip that were changed")
            stays(r, others)
            r.power_off()
            real(r, then)
            is_(r, "a UBI that reads right finds", vm.model.look(r.memory)["why"], [])
        except Exception as e:
            print(f"FAIL  {r.name}: {e}", flush=True)
            failed = True
        r.close()

    with concurrent.futures.ThreadPoolExecutor(t.jobs) as pool:
        list(pool.map(one, [c for c in cases if not t.only or c[0] in t.only]))
    plain.close()
    return base


def story_held(t):
    """a start that was not clean, from the inside: what runs, what is said, where it
    leads, and that nobody is locked out"""
    base = known(t, "held")
    ASK = "boot-guard state | grep -v remaining | xargs" + SAYS + "boot-guard status" + SAYS + "slot status\n"

    # it is judged like any other start, and nothing is written
    r = base.copy("held-known")
    was = r.raw(range(8, 4096))
    # "while it is judged": with this shell in the place of the watch, or it is over too soon
    r.openwrt(more=missed(r), job=READY + "echo $$ $$ >/tmp/boot-guard.pid; boot-guard status" + SAYS + "rm /tmp/boot-guard.pid\n" + UP + SLOT + SETTINGS + "echo JOB $(cat /etc/mine) $(ls /etc/banner 2>&1)\necho x >/etc/new && echo JOB root can be written\n" + READY + ASK +
              "slot keep '{\"dry_run\":false}'\nboot-guard stock later" + SAYS + UPGRADE.replace(READY, "") % (t.upgrade.stat().st_size, "-v") + f"echo JOB $(cat {CHIP}/ops) writes and erases; reboot\n")
    said = job(r)
    judged, said = said[:2], said[2:]
    is_(r, "the kernel's log", bool([l for l in r.log if re.search(HELD, l)]), True)
    is_(r, "the settings that were saved, in RAM", said[:3], lambda s: s[0] == "overlay name mine version old" and s[1].startswith("mine ") and "No such file" in s[1] and s[2] == "root can be written")
    is_(r, "status while it is judged", judged, lambda s: s[0] == ODD and s[1].startswith("Stock comes back unless this start works out within 200 s: ") and s[1].endswith("Then OpenWrt stays until the next restart, and that is stock."))
    is_(r, "state after that", said[3], "flash=held flags=ro next=2 ever=1 known=1 crashes=0 watch=0 limit=200 stock=1 settings=ram")
    is_(r, "status", said[4:6], [ODD, "OpenWrt stays until the next restart. The next start is the stock firmware."])
    is_(r, "the web page", said[6], lambda s: '"state":"trial"' in s and '"armed":false' in s and '"next_slot":"A"' in s)
    is_(r, "keep there", said[7], lambda s: s.startswith('{"ok":false') and "Theflashcannotbewrittennow,sothebootflagsstayastheyare." in s and "oddatthisstart" in s)
    is_(r, "boot-guard stock later", said[8], "The next start is the stock firmware.")
    is_(r, "sysupgrade", [l for l in r.log if "Install from the stock firmware" in l], lambda s: len(s) == 1 and ODD in s[0])
    is_(r, "it says", said[-2:], ["sysupgrade said 1", "0 writes and erases"])
    stays(r, was, "blocks anywhere on the chip that were changed")
    real(r, "2")
    r.uboot(job=CHOOSE)
    real(r, "1")
    r.openwrt(job=READY + SETTINGS + "ls /etc/new" + SAYS + "reboot\n")
    is_(r, "chosen again: a clean start, with the settings from before", job(r), lambda s: s[0] == "overlay ubifs name mine version old" and "No such file" in s[1])
    r.close()

    # one that has never worked has to be kept by hand
    r = new_router(t, "held-new")
    r.uboot()
    r.openwrt(more=missed(r), job=UP + "boot-guard status" + SAYS)
    is_(r, "a new image ends after its time", bool(r.wait("nobody confirmed this start for 200 s: restarting into the stock firmware")), True)
    is_(r, "status", job(r)[1:], lambda s: len(s) == 1 and s[0].startswith("Stock comes back 200 s after the start"))
    real(r, "2")
    r.close()

    # the owner lets it write
    r = base.copy("held-write")
    others = foreign(r)
    r.openwrt(more=missed(r), job=READY + "boot-guard write" + SAYS + "boot-guard write" + SAYS + "boot-guard state | grep -E 'fla|next|sett' | xargs" + SAYS + "boot-guard status" + SAYS + "boot-guard keep" + SAYS + "reboot\n")
    said = job(r)
    is_(r, "boot-guard write", said[0], "OpenWrt can write its own volumes again. The settings of this start stay in RAM, and the boot flags are as they were. The next start is the stock firmware.")
    is_(r, "once more, the state, status, and keep", said[1:], ["This start is not held: it can write", "flash=rw flags=rw next=2 settings=ram",
        RAM, "The next start is the stock firmware, unless 'boot-guard keep' is given.", "OpenWrt stays."])
    stays(r, others)
    real(r, "1")
    r.close()

    # the flags do not lead to stock: then it has to write, or every start is this one
    r = base.copy("held-noway")
    r.uboot(look=True, job=flags(1, 1, -1))
    real(r, "1")
    others = foreign(r)
    r.openwrt(more=missed(r))
    is_(r, "boot_try -1: it writes all the same", bool(r.wait("But there would be no way back to stock at the next start: the boot flags do not lead there")), True)
    r.wait("the boot flags were 1/1/-1, now 1/1/0: done", client=False)
    r.power_off()
    stays(r, others)
    real(r, "2")
    r.close()

    # bank 2 is broken in the flash itself: then the next start must not be stock
    r = base.copy("held-broken")
    r.lose(3, 9)
    others = foreign(r)
    r.openwrt(more=missed(r), job=UP + "boot-guard status" + SAYS)
    is_(r, "bank 2 is broken: it writes all the same", bool(r.wait("But there would be no way back to stock at the next start: block 9 of boot2|the part kernel-1 of boot2")), True)
    r.wait("the boot flags were 1/1/0, now 1/1/1: done", client=False)
    is_(r, "status", r.wait("JOB The stock"), lambda s: s.startswith("JOB The stock firmware in bank 2 is not whole: "))
    r.power_off()
    stays(r, others)
    real(r, "1")
    r.close()

    # a flash that is odd for good: a block that is free and can never be read
    r = base.copy("held-always")
    others = foreign(r)
    ALWAYS = "simnand.rules=2:3500:3500:0:63:0:0"
    for n in 1, 2, 3:
        r.openwrt(more=ALWAYS, job=READY + SETTINGS + NAME % f"mine{n}" + note("/tmp/saved2") + "boot-guard keep" + SAYS + "reboot\n")
        said = job(r)
        is_(r, f"start {n} on a flash that is odd for good", [said[0], said[-1]], [f"overlay name mine{n - 1 or ''} version old", "OpenWrt stays."])
        real(r, "1")
    r.openwrt(more=ALWAYS, job=READY + "reboot\n")
    job(r)
    is_(r, "one that nobody lets write leads to stock", any("this start works, and OpenWrt stays until the next restart. The next start is the stock firmware." in l for l in r.log), True)
    stays(r, others)
    real(r, "2")
    r.close()
    return base


def story_opened(t):
    """A volume of stock's is opened for writing while a start is held, and then UBI is
    told to write all the same. What was open could change stock then"""
    r = known(t, "opened")
    before, others = vm.model.look(r.memory), foreign(r)
    parts = {3: 9, 5: 3, 6: 1, 7: 1, 8: 0, 9: 1, 10: 1}
    r.openwrt(more=missed(r), job=READY + f"""cat >/tmp/opened.uc <<'E'
        // UBI_IOCEBCH: exchanges one block, all of it
        import {{ open, writefile, IOC_DIR_WRITE }} from 'fs';
        const parts = {{ {", ".join(f"'{v}': {n}" for v, n in parts.items())} }}, files = {{}};
        let data = 'XXXXXXXX';
        while (length(data) < {vm.LEB}) data += data;
        for (let v in parts) files[v] = open(`/dev/ubi0_${{v}}`, 'r+');
        writefile('/sys/class/ubi/ubi0/ro_mode', '0');
        for (let v, f in files) {{
            if (!f) {{ print(`${{v}} not opened\n`); continue; }}
            const asked = f.ioctl(IOC_DIR_WRITE, 0x40044f02, null, chr(parts[v], 0, 0, 0, 0, 0xf0, 1, 0, 3, 0, 0, 0, 0, 0, 0, 0));
            print(`${{v}} OPENED, exchange ${{asked == null ? 'refused' : 'accepted'}}, written ${{f.write(substr(data, 0, {vm.LEB}))}} ${{f.close()}}\n`);
        }}
E
ucode /tmp/opened.uc""" + SAYS + "echo JOB ro_mode $(cat /sys/class/ubi/ubi0/ro_mode)\nmkdir -p /tmp/m; mount -t ubifs ubi0:rootfs_data /tmp/m && echo x >/tmp/m/upper/etc/later && sync && umount /tmp/m && echo JOB settings written\n"
              "boot-guard keep" + SAYS + "reboot\n")
    said = job(r)
    is_(r, "the start was held", bool([l for l in r.log if re.search(HELD, l)]), True)
    is_(r, "the volumes of the others, opened for writing", said[:len(parts)], [f"{v} not opened" for v in parts])
    is_(r, "after that UBI writes our own", said[len(parts):], ["ro_mode 0", "settings written", "OpenWrt stays."])
    stays(r, others)
    sums = vm.model.look(r.memory)["sums"]
    is_(r, "what stock and the calibration read as", [v for v in ("boot2", "rootfs2", "overlay2", "art", "boarddata") if sums.get(v) != before["sums"][v]], [])
    real(r, "1")
    r.uboot(job=flags(2, 2, -1))
    real(r, "2")
    return r


def story_hands(t):
    """mistakes by hand, as root: what is not ours cannot be written, erased, removed or
    renamed, and our own volumes neither removed nor resized"""
    r = known(t, "hands")
    others, table = foreign(r), vm.model.look(r.memory)["volumes"]
    U = "/dev/ubi0"
    tries = [f"ubiupdatevol {U}_{n} -t" for n in (3, 5, 6, 7, 8, 9, 10)] + [f"ubiupdatevol {U}_3 /etc/passwd", f"dd if=/etc/passwd of={U}_5 bs=2048 count=1"] + [
        f"ubirmvol {U} -N {v}" for v in ("boot2", "overlay2", "art", "lastlog", "boot1", "rootfs_data")] + [
        f"ubimkvol {U} -N mine -s 1MiB", f"ubirsvol {U} -N overlay2 -s 1MiB", f"ubirsvol {U} -N rootfs_data -s 1MiB", f"ubirename {U} boot2 old2", f"ubirename {U} boot1 boot2 boot2 boot1",
        "dd if=/dev/zero of=/dev/mtd1 bs=2048 count=1", "dd if=/dev/zero of=/dev/mtdblock1 bs=2048 count=1", "dd if=/dev/zero of=/dev/mtd0 bs=2048 count=1", "mtd erase ubi", "mtd write /etc/passwd ubi", "mtd erase u-boot",
        "ubiformat -y /dev/mtd1", "ubidetach -m 1", "mount -t ubifs ubi0:overlay2 /tmp/m && echo x >/tmp/m/x", "mount -t ubifs -o rw ubi0:lastlog /tmp/m && echo x >/tmp/m/x",
        "echo 1 >/sys/class/ubi/ubi0/ro_mode", "echo 0 >/sys/class/ubi/ubi0/ro_mode"]
    erase = ("cat >/tmp/erase.uc <<'E'\nimport { open, IOC_DIR_WRITE } from 'fs';\nconst f = open(ARGV[0], ARGV[1]);\n"
             "print(ARGV[0], ' ', ARGV[1], ' ', f ? f.ioctl(IOC_DIR_WRITE, 0x4f, 1, '\\0\\0\\0\\0') ?? 'no' : 'not opened', '\\n');\nE\n"
             f"for v in 3 5 7 8 9; do for m in r r+; do ucode /tmp/erase.uc {U}_$v $m" + SAYS + "done; done\n")
    r.openwrt(job=READY + "mkdir -p /tmp/m\n" + "".join(f"( {c} ) >/tmp/said 2>&1 && echo 'JOB WORKED: {c}'\n" for c in tries) + erase +
              f"echo JOB ro_mode $(cat /sys/class/ubi/ubi0/ro_mode)\n" + SETTINGS + "boot-guard keep" + SAYS + "sync; reboot\n")
    said = job(r)
    is_(r, f"of {len(tries)} commands that must not work", [s for s in said if s.startswith("WORKED")], [])
    is_(r, "erasing a block of theirs", [s for s in said if s.startswith(U + "_")], lambda s: len(s) == 10 and all(l.endswith((" no", " not opened")) for l in s))
    is_(r, "after all that UBI still writes our own", said[-3:], ["ro_mode 0", "overlay ubifs name mine version old", "OpenWrt stays."])
    stays(r, others)
    is_(r, "the list of volumes is as before", vm.model.look(r.memory)["volumes"] == table, True)
    real(r, "1")
    return r


def story_scrub(t):
    """Reading has to correct bits, and one page of the same block is read wrong just
    then, with no error. UBI moved such a block, wrote what it had read, and erased the
    good one. Now nothing is moved. And that alone is no reason not to write"""
    base = new_router(t, "scrub", bank1="notools", volume=False)
    base.uboot()

    def one(case):
        global failed
        name, vol, part, page, kind = case
        r = base.copy(f"scrub-{name}")
        try:
            others, n = foreign(r), newest(r, vol, part)
            rule = f"5:{n}:{n}:2:2:0:1;{kind}:{n}:{n}:{page}:{page}:0:1"
            r.openwrt(more="simnand.flip=60", job=UP + WRITE_TEST + "read_volumes" + SAYS + f"echo '{rule}' >{CHIP}/rules; echo 3 >/proc/sys/vm/drop_caches; dd if=/dev/ubi0_{vol} bs=2048 skip={62 * part} count=1 of=/dev/null 2>/dev/null\n"
                      f"sleep 8; echo JOB ro_mode $(cat /sys/class/ubi/ubi0/ro_mode) writes and erases $(cat {CHIP}/ops); sleep 1; echo b >/proc/sysrq-trigger\n")
            said = job(r)
            is_(r, "read_volumes", said[0], lambda s: s.startswith("good: a clean start, ") and int(s.split()[4]) > 0)
            is_(r, "UBI", said[1:], ["ro_mode 0 writes and erases 0"])
            stays(r, others)
            r.power_off()
            real(r, "2")
        except Exception as e:
            print(f"FAIL  {r.name}: {e}", flush=True)
            failed = True
        r.close()

    with concurrent.futures.ThreadPoolExecutor(t.jobs) as pool:
        list(pool.map(one, [("boot2", 3, 9, 20, 1), ("boot2-stale", 3, 9, 20, 3), ("rootfs2", 5, 40, 33, 1), ("art", 8, 0, 3, 11), ("boarddata", 9, 0, 3, 7)]))
    return base


def story_numbers(t):
    """Our kernel has written the boot flags, and at the next start U-Boot does not see the
    block that was written last. It then mends what it takes for the newest state, with
    blocks of its own. One of them used to get the number of the block it had not seen, and
    the start after that refused the whole flash"""
    r = known(t, "numbers")
    others = foreign(r)
    LIB = ". /lib/upgrade/mt41p-bank.sh\n"
    states = {"stock": "mt41p_flags 2 -1 ''", "good": "mt41p_flags 1 1 abcdef01:0", "judged": "mt41p_flags 1 1 abcdef01:0; mt41p_flags 1 0 abcdef01:0"}
    bases = {}
    for name, do in states.items():
        bases[name] = r.copy(f"numbers-{name}")
        quick(bases[name], LIB + do + "; echo JOB $?\n")
        bases[name].power_off()
        is_(bases[name], "the flags are written", [l for l in bases[name].log if l.startswith("JOB ")], ["JOB 0"])

    def one(case):
        global failed
        name, back, page, kind = case
        c = bases[name].copy(f"numbers-{name}-{back}-{page}-{kind}")
        try:
            hs = c.headers()
            block = sorted(hs, key=lambda n: hs[n][2])[-1 - back]
            # it tries four times when the chip says that there is an error
            first = c.real(fault=f"{kind}:{block}:{page}:{4 if kind == 2 else 1}")
            then = c.real()
            what = {(TABLE, 0): "copy 1 of the volume table", (TABLE, 1): "copy 2 of the volume table"}.get(hs[block][:2], f"part {hs[block][1]} of volume {hs[block][0]}")
            changed = [n for n, s in c.raw(others).items() if s != others[n]]
            good = first["hits"] and then["bank"] in ("1", "2") and not changed and not vm.model.look(c.memory)["why"]
            print(f"{'ok   ' if good else 'FAIL '} {c.name}: U-Boot reads page {page} of {what} {'as empty' if kind == 1 else 'with an error'}, {'the newest block' if not back else 'the one before'}: "
                  f"bank {first['bank']}, at the next start bank {then['bank']}{'' if good else ': ' + str(re.findall('ubi0 error: .*', then['text'])[:2]) + str(changed)}", flush=True)
            failed |= not good
        except Exception as e:
            print(f"FAIL  {c.name}: {e}", flush=True)
            failed = True
        c.close()

    with concurrent.futures.ThreadPoolExecutor(t.jobs) as pool:
        list(pool.map(one, [(name, back, page, kind) for name in states for back, page in ((0, 1), (0, 0), (1, 1)) for kind in (1, 2)]))
    for b in bases.values():
        b.close()
    return r


def story_noanswer(t):
    """A block of ours gives no answer just when it is to be erased. It used to be marked
    as bad for that, which is for good. Now it is only not used any more in this start"""
    r = known(t, "noanswer")
    others = foreign(r)
    BAD = "$(cat /sys/class/ubi/ubi0/bad_peb_count)"
    for name, vol, part, kind, do, mode in (("env1", 0, 0, 8, ". /lib/upgrade/mt41p-bank.sh; mt41p_flags 1 1 abcdef01:0; mt41p_flags 1 1 abcdef01:1", 0),
                                            ("boot1", 2, 5, 8, "head -c 3600000 /dev/urandom | ubiupdatevol /dev/ubi0_2 -s 3600000 -", 0),
                                            # a driver that has waited in vain: nobody knows what is going on
                                            ("timeout", 2, 5, 13, "head -c 3600000 /dev/urandom | ubiupdatevol /dev/ubi0_2 -s 3600000 -", 1)):
        c = r.copy(f"noanswer-{name}")
        n = newest(c, vol, part)
        quick(c, f"echo JOB bad {BAD}\necho '{kind}:{n}:{n}:1:1:0:12' >{CHIP}/rules\n{do}; echo JOB done $?\nsleep 2; echo JOB bad {BAD}, ro_mode $(cat /sys/class/ubi/ubi0/ro_mode), $(cat {CHIP}/hits) times no answer\n")
        said = [l[4:] for l in c.log if l.startswith("JOB ")]
        is_(c, f"block {n}", said, lambda s: len(s) == 3 and s[2].startswith(f"{s[0]}, ro_mode {mode}, ") and not s[2].endswith(", 0 times no answer") and (mode or s[1] == "done 0"))
        is_(c, "marked bad", [l for l in c.log if "marked bad" in l], [])
        c.power_off()
        stays(c, others)
        real(c, "1" if vol == 0 else "2")
        is_(c, "a UBI that reads right finds", vm.model.look(c.memory)["why"], [])
        if not mode:
            quick(c, "echo JOB ro_mode $(cat /sys/class/ubi/ubi0/ro_mode)\n")
            is_(c, "the start after that is clean, and can use the block again", [l for l in c.log if l.startswith("JOB ")], ["JOB ro_mode 0"])
        c.close()
    return r


OURS = "active_image", "new_image", "boot_try", "mt41p_start"


def others_of(env):
    return {k: v for k, v in env.items() if k not in OURS}


def quick(r, job, more="", limit=200):
    """our kernel with nothing running but this job. Says whether it came to an end"""
    r.start(f"root=/dev/vda init=/vm/uboot-init vm=job vm=look {vm.RO}{more}", job)
    try:
        r.wait(None, limit, client=False)
        return True
    except TimeoutError:
        return False


def story_envreads(t):
    """U-Boot's environment is read wrong while the boot flags are set: one copy or both,
    in each of the looks at it. fw_setenv then took the older copy, or values of its
    own, and mt41p_flags said that all was well"""
    base = new_router(t, "envreads", volume=False)
    base.real()
    was = others_of(vm.model.look(base.memory)["env"])
    blocks = newest(base, 0, 0), newest(base, 1, 0)
    LIB = ". /lib/upgrade/mt41p-bank.sh\n"
    r = base.copy("envreads-count")
    quick(r, LIB + f"echo '0:{blocks[0]}:{blocks[0]}:10:10:0:0' >{CHIP}/rules; mt41p_flags 1 1 abcdef01:0; echo JOB $? $(cat {CHIP}/hits)\n")
    said = [l[4:] for l in r.log if l.startswith("JOB ")]
    is_(r, "without a fault: the result, and how often it reads a copy", said, lambda s: s[0].startswith("0 "))
    looks = int(said[0].split()[1])
    r.close()

    def one(case):
        global failed
        copies, k = case
        r = base.copy(f"envreads-{copies}-{k}")
        try:
            rule = ";".join(f"7:{blocks[int(c) - 1]}:{blocks[int(c) - 1]}:10:10:{k}:1" for c in copies)
            quick(r, LIB + f"echo '{rule}' >{CHIP}/rules; mt41p_flags 1 1 abcdef01:0; echo JOB said $? hits $(cat {CHIP}/hits)\n")
            said = [l[4:] for l in r.log if l.startswith("JOB ")]
            seen = vm.model.look(r.memory)
            lost = [k_ for k_ in {*was, *others_of(seen["env"])} if was.get(k_) != seen["env"].get(k_)]
            state = "/".join(seen["env"].get(k_, "-") for k_ in OURS[:3])
            good = not lost and not seen["why"] and state in ("1/1/0", "1/1/1") and (state == "1/1/1") >= said[0].startswith("said 0")
            print(f"{'ok   ' if good else 'FAIL '} {r.name}: copy {' and '.join(copies)} read wrong at look {k + 1} of {looks}: {said}, flags {state}, other variables that changed: {len(lost)}", flush=True)
            failed |= not good
            if lost:
                real(r, lambda s: s in "12")
        except Exception as e:
            print(f"FAIL  {r.name}: {e}", flush=True)
            failed = True
        r.close()

    with concurrent.futures.ThreadPoolExecutor(t.jobs) as pool:
        list(pool.map(one, [(copies, k) for k in range(looks) for copies in ("12", "1", "2")]))
    return base


def story_random(t):
    """Single and double misreads: any page, any kind, while UBI attaches or later, with
    and without a pulled plug. Then a model of UBI and the router's real U-Boot look at
    the chip. --cases and --seed say how many and which"""
    base = new_router(t, "random")
    base.real()
    base.openwrt(job=NAME % "mine" + READY + "sync; reboot\n")
    base.wait(None)
    base.uboot(job=CHOOSE)
    base.real()
    before, others, hs = vm.model.look(base.memory), foreign(base), base.headers()
    theirs = [n for n, h in hs.items() if n in others]
    free = [n for n in range(8, 4096) if n not in hs and n not in vm.model.BAD]
    LIB = ". /lib/upgrade/mt41p-bank.sh\n"
    root, boot = t.root["new"].stat().st_size, t.kernel["new"].stat().st_size
    TAR = "tar xOf /dev/vdc sysupgrade-gxgroup_mt41p"
    MOUNT = "mkdir -p /tmp/m; mount -t ubifs ubi0:rootfs_data /tmp/m && "
    # what runs while the flash is read wrong. The upgrade is that of platform.sh
    does = {"nothing": "sleep 2\n", "flags": LIB + "mt41p_flags 1 1 abcdef01:0; mt41p_flags 1 0 abcdef01:0\n",
            "boot1": "head -c 3600000 /dev/urandom >/tmp/x; ubiupdatevol /dev/ubi0_2 /tmp/x\n",
            "settings": MOUNT + "head -c 900000 /dev/urandom >/tmp/m/upper/x; sync; rm -f /tmp/m/upper/x; echo y >/tmp/m/upper/y; sync; umount /tmp/m\n",
            "reading": "for i in 0 1 3 5 8 9; do cat /dev/ubi0_$i >/dev/null; done; " + LIB[:-1] + "; mt41p_stock_ok read; echo JOB bank 2: $?, $MT41P_WHY; sleep 2\n",
            "upgrade": LIB + f"mt41p_flags 1 0 '' && {TAR}/root | ubiupdatevol /dev/ubi0_4 -s {root} - && {TAR}/kernel | ubiupdatevol /dev/ubi0_2 -s {boot} - && ubiupdatevol /dev/ubi0_11 -t && {MOUNT}echo z >/tmp/m/z; umount /tmp/m; mt41p_flags 1 1 ''\n",
            "mending": LIB + "mt41p_env_mend; mt41p_flags 1 1 abcdef01:1; mt41p_flags 2 -1 ''\n"}
    bad, words = [], collections.Counter()

    def one(seed):
        global failed
        rnd = random.Random(seed)
        r = base.copy(f"random-{seed}")
        try:
            rules = []
            for _ in range(rnd.choice([1, 2])):
                n = rnd.choice([newest(r, TABLE, 1), newest(r, TABLE, 0), newest(r, 0, 0), newest(r, 1, 0), rnd.choice(theirs), rnd.choice(theirs), rnd.choice(list(hs)), rnd.choice(free), rnd.choice(free[:40])])
                page = rnd.choice([0, 0, 1, 1, 2, rnd.randrange(2, 64)])
                kind = rnd.choice([1, 1, 2, 3, 4, 5, 6, 7, 7, 8, 9, 10, 11, 12])
                # UBI tries four times when the chip says that there is an error
                times = rnd.choice([1, 1, 1, 2, 4, 9, 0]) if kind not in (2, 8, 10, 12) else rnd.choice([1, 4, 4, 8, 0])
                rules.append(f"{kind}:{n}:{n}:{page}:{page}:{rnd.choice([0, 0, 0, 1, 2, 3, 5, 9])}:{times}")
            rule, when = f"rules={';'.join(rules)}", rnd.choice(["attaching", "attaching", "running"])
            if rnd.random() < 0.2:
                rule, when = f"rnd={seed + 1}:{rnd.choice([300, 3000, 9000, 20000])}:{0x1FDE}:{rnd.choice([1, 2])}", "anywhere"
            do = rnd.choice(list(does))
            cut = rnd.choice([rnd.randrange(1, 140), rnd.randrange(1, 9000)]) if rnd.random() < 0.4 else 0
            # as boot-guard does when there is no other way, and "boot-guard write"
            unlock = rnd.random() < 0.4
            what = f"{when}, {rule}, then {do}{', cut at ' + str(cut) if cut else ''}{', told to write' if unlock else ''}"
            done = quick(r, (f"echo '{rule.split('=', 1)[1]}' >{CHIP}/{rule.split('=')[0]}\n" if when == "running" else "") + (f"echo {cut} >{CHIP}/cut\n" if cut else "") +
                         # no UBI, no root file system: a panic, a restart, and stock (the story misread)
                         "[ -e /sys/class/ubi/ubi0 ] || { echo JOB does not attach; sleep 1; echo b >/proc/sysrq-trigger; sleep 60; }\n"
                         "echo JOB mode $(cat /sys/class/ubi/ubi0/ro_mode)\n" + ("echo 0 >/sys/class/ubi/ubi0/ro_mode\n" if unlock else "") + does[do] +
                         f"echo JOB hits $(cat {CHIP}/hits), mode $(cat /sys/class/ubi/ubi0/ro_mode), writes $(cat {CHIP}/ops)\n", more=f"simnand.{rule}" if when != "running" else "", limit=300)
            r.power_off()
            said = [l[4:] for l in r.log if l.startswith("JOB ")]
            seen, now = vm.model.look(r.memory), r.raw(others)
            wrong = list(seen["why"]) + ([] if done else ["it hangs"])
            wrong += [f"block {n} of volume {hs[n][0]} was changed" for n in others if now[n] != others[n]][:5]
            wrong += [f"the volume {i}" for i, v in before["volumes"].items() if seen["volumes"].get(i, (0, 0))[:2] != v[:2]]
            wrong += [f"{v} is not as before" for v in ("boot2", "rootfs2", "overlay2", "art", "boarddata") if seen["sums"].get(v) != before["sums"][v]]
            wrong += [f"{len(d)} other variables of U-Boot" for d in [set(others_of(seen["env"]).items()) ^ set(others_of(before["env"]).items())] if d]
            wrong += [l for l in r.log if "assert failed" in l or "written twice" in l or "Oops" in l][:2]
            got = r.real()
            if got["bank"] not in ("1", "2"):
                wrong.append("NOTHING STARTS: " + got["text"][-200:])
            elif got["bank"] == "1":
                left = vm.model.look(r.memory)["env"]
                if [left.get(k) for k in OURS[:3]] != ["1", "1", "0"]:
                    wrong.append("the start after this one is not stock")
            print(f"{'FAIL ' if wrong else 'ok   '} random {seed}: {what}: {said}, then bank {got['bank']}{': ' + str(wrong) if wrong else ''}", flush=True)
            words[("held" if "mode 2" in said[0] else "does not attach" if "attach" in said[0] else "clean") if said else "no start"] += 1
            if wrong:
                failed = True
                bad.append(seed)
        except Exception as e:
            print(f"FAIL  random {seed}: {type(e).__name__} {e}", flush=True)
            failed = True
            bad.append(seed)
        r.close()

    with concurrent.futures.ThreadPoolExecutor(t.jobs) as pool:
        list(pool.map(one, range(t.seed, t.seed + t.cases)))
    print(f"      random: {t.cases} cases from seed {t.seed}, starts: {dict(words)}, wrong: {sorted(bad)}", flush=True)
    return base


def story_whole(t):
    """Bank 2 is damaged while OpenWrt runs. U-Boot would stop there for good, so
    nothing of ours may lead there, and it has to say what to do"""
    CHECK = ". /lib/upgrade/mt41p-bank.sh\nt=$(cut -d. -f1 /proc/uptime); mt41p_stock_ok read; echo JOB $? $MT41P_WHY; echo JOB $(($(cut -d. -f1 /proc/uptime) - t)) s\n"
    # mt41p_stock_ok passes when the check itself does not work, so ask that, too
    RAN = "ucode /lib/upgrade/mt41p-whole.uc 3 5; echo JOB the check itself $?\n"
    r = new_router(t, "whole", volume=False)
    r.uboot(look=True, job=CHECK + RAN)
    is_(r, "bank 2 is whole", [l[4:] for l in r.log if l.startswith("JOB ")][::2], ["0", "the check itself 0"])
    # the real one, when the backup is there
    for n, file in (3, "ubi0_3-boot2.bin"), (5, "ubi0_5-rootfs2.bin"):
        file = t.uboot.parent / file
        if file.exists():
            c = r.copy(f"whole-real{n}")
            c.uboot(look=True, disk=file, job=f"head -c {file.stat().st_size} /dev/vdc | ubiupdatevol /dev/ubi0_{n} -s {file.stat().st_size} -\n" + CHECK + RAN)
            is_(c, f"the stock firmware's own {file.stem[7:]}", [l[4:] for l in c.log if l.startswith("JOB ")][::2], ["0", "the check itself 0"])
            c.close()

    def once(c, vol, part, page, kind=1, times=1):
        """this page is read wrong, though it is all right in the flash"""
        n = newest(c, vol, part)
        return f"echo '{kind}:{n}:{n}:{page}:{page}:0:{times}' >{CHIP}/rules\n"

    kernel = t.kernel["stock"].stat().st_size
    SUM, LOST = "the part kernel-1 of boot2 does not have its check sum any more", "cannot be read (block "
    cases = [("a block of its kernel is lost", lambda c: c.lose(3, 9), "block 9 of boot2 is lost"),
             ("its first block is lost", lambda c: c.lose(3, 0), "block 0 of boot2 is lost"),
             ("its last block is lost", lambda c: c.lose(3, (kernel - 10) // vm.LEB), " of boot2 is lost"),
             ("one bit of its kernel is wrong", lambda c: c.flip(3, 2000000), SUM),
             ("a block of its root file system is lost", lambda c: c.lose(5, 40), "block 40 of rootfs2 is lost"),
             ("one page of its root file system is lost for good", lambda c: once(c, 5, 40, 33, times=0), "a page of block 40 of rootfs2 is lost (block "),
             ("one page of its kernel cannot be corrected for good", lambda c: once(c, 3, 9, 20, 10, 0), LOST),
             ("one page of its kernel is read wrong once", lambda c: once(c, 3, 9, 20), None),
             ("one page of its root file system is read wrong once", lambda c: once(c, 5, 40, 33, 12), None),
             ("one header is read wrong once", lambda c: once(c, 5, 40, 1), None)]
    for i, (what, harm, why) in enumerate(cases):
        c = r.copy(f"whole-{i}")
        lie = harm(c) or ""
        c.uboot(look=True, job=lie + CHECK + "boot-guard stock" + SAYS + "boot-guard stock later >/dev/null 2>&1; echo JOB $?\n")
        said = [l[4:] for l in c.log if l.startswith("JOB ")]
        if why:
            is_(c, what, said[0], lambda s: s.startswith("1 ") and why in s)
            # this is not OpenWrt from bank 1, so it cannot write the flags, and still says it
            is_(c, "boot-guard stock", said[2:], lambda s: len(s) == 5 and s[0].startswith("The stock firmware in bank 2 is not whole: ") and "The next start is OpenWrt. But when" in s[1] and s[-1] == "1")
        else:
            is_(c, f"{what}: bank 2 is whole", said[0], "0")
        c.close()

    # nobody can reach a new image, and there is nothing to go back to
    for image, words in ("old", "OpenWrt stays."), ("notools", "OpenWrt stays until the next restart."):
        c = new_router(t, f"whole-stays-{image}", bank1=image, volume=False)
        c.lose(3, 9)
        c.uboot()
        # from the start on: on a busy PC it could be found good before that
        c.openwrt(job=SLOT + "/etc/init.d/uhttpd stop; /etc/init.d/dropbear stop\nwhile [ $(cut -d. -f1 /proc/uptime) -lt 420 ]; do sleep 5; done; echo JOB still up\n"
                  "boot-guard state | grep -E 'next|stock' | xargs" + SAYS + "boot-guard status" + SAYS + "slot status\nslot revert '{\"dry_run\":false}'\nboot-guard keep" + SAYS + "boot-guard stock" + SAYS + "reboot\n")
        is_(c, "after the limit", bool(c.wait("for 200 s. But the stock firmware in bank 2 is not whole: block 9 of boot2 is lost. So OpenWrt goes on", client=False)), True)
        c.wait("JOB still up", client=False)
        said = job(c)
        NOT_WHOLE = "The stock firmware in bank 2 is not whole: block 9 of boot2 is lost. It was read twice, from the flash itself."
        WHAT = "What to do: notes/way-back.md, \"When bank 2 is not whole\"."
        NEXT = "The next start is OpenWrt. But when that start fails or loses power, U-Boot goes to bank 2, and then nothing may start any more." if image == "old" else \
            "Do not restart and do not pull the plug: U-Boot goes there at the next start, and then nothing may start any more."
        is_(c, "state", said[1], f"next={1 if image == 'old' else 2} stock=0")
        # a block of boot2 is missing, so the start was not clean. Without the program for the flags it stays like that
        BROKEN = [NOT_WHOLE, NEXT] + ([] if image == "old" else ["This start cannot write the flash, so it cannot change that."]) + [WHAT]
        STATUS = BROKEN + [RAM if image == "old" else ODD]
        is_(c, "status", said[2:2 + len(STATUS)], STATUS)
        said = said[len(STATUS) - 3:]
        is_(c, "the web page", said[5], lambda s: '"image0_is_valid":0' in s and '"state":"unknown"' in s and "block9ofboot2islost" in s)
        is_(c, "revert there", said[6], lambda s: s.startswith('{"ok":false') and "block9ofboot2islost" in s and '"rebooting":false' in s)
        is_(c, "boot-guard keep", said[7], words)
        is_(c, "boot-guard stock still refuses", said[8:], BROKEN + ["Nothing was changed. Now 'boot-guard keep'."])
        c.close()

    # the last resort in notes/way-back.md: an image that names bank 2, too
    c = new_router(t, "whole-back", volume=False)
    c.lose(3, 9)
    real(c, "1")
    c.openwrt(back=True, job=READY + "boot-guard keep" + SAYS + "ubiupdatevol /dev/ubi0_3 -s %d - </dev/vdc && sync && echo JOB written\n" % kernel + CHECK + "boot-guard stock\n", disk=t.kernel["stock"])
    is_(c, "boot2 written back, and read from the chip", job(c)[:3], ["OpenWrt stays.", "written", "0"])
    real(c, "2")
    c.uboot(look=True)
    untouched(c)
    c.close()

    # the plug is pulled there
    c = r.copy("whole-plug")
    c.lose(3, 9)
    c.uboot()
    c.openwrt(job="/etc/init.d/uhttpd stop; /etc/init.d/dropbear stop\n")
    c.wait("So OpenWrt goes on", client=False)
    time.sleep(10)
    c.power_off()
    is_(c, "the plug is pulled after the limit: next bank", c.uboot(), "1")
    c.close()
    return r


def story_block(t):
    """blocks that wear out: one that says so, and one that does not"""
    r = new_router(t, "block")
    size = t.upgrade.stat().st_size
    start(r, NAME % "mine" + f"{READY}echo 10 >{CHIP}/wear; boot-guard keep | sed 's/^/JOB /'; echo 3000 >{CHIP}/wear\n" + UPGRADE.replace(READY, "") % (size, "-v"), None)
    said = job(r)
    is_(r, "one in the flags, one in the upgrade", said[:1], ["OpenWrt stays."])
    is_(r, "marked bad", sum("marked bad" in l for l in r.log), 2)
    is_(r, "next bank", r.uboot(look=True) and r.flags, "1/1/1")
    is_(r, "bank 1", bank1(r), "new")
    untouched(r)
    said = start(r, READY + SETTINGS + f"echo 3000 >{CHIP}/tear; head -c {size} /dev/vdc >/tmp/fw.bin; sysupgrade /tmp/fw.bin\n") and job(r)
    is_(r, "starts, with the settings", said, ["overlay ubifs name mine version new"])
    is_(r, "a page that cannot be read back ends the upgrade", any("The upgrade failed: the next start is the stock firmware." in l for l in r.log), True)
    is_(r, "next bank", r.uboot(), "2")
    untouched(r)
    return r


def story_full(t):
    """nothing left in the volume for the settings"""
    r = new_router(t, "full", volume=False)
    r.uboot(job=MORE.replace("128MiB", "8MiB"))
    size = t.upgrade.stat().st_size
    start(r, NAME % "mine" + READY + "cat /dev/urandom >/root/fill; uci set system.@system[0].hostname=other; uci commit system; sync\n"
          "echo JOB $(df /overlay | sed -n '2s/.* \\([0-9]*%\\) .*/\\1/p') $(uci get system.@system[0].hostname); reboot\n", None)
    is_(r, "full", job(r), lambda s: s[0].startswith("100% "))
    said = start(r, READY + SETTINGS + UPGRADE.replace(READY, "") % (size, "-v")) and job(r)
    is_(r, "starts and stays", said, lambda s: s and s[0] in ("overlay ubifs name mine version old", "overlay ubifs name other version old"))
    said = start(r, READY + SETTINGS + "ls /root/fill | sed 's/^/JOB /'; reboot\n") and job(r)
    is_(r, "after an upgrade", said, lambda s: s in (["overlay ubifs name mine version new"], ["overlay ubifs name other version new"]))
    r.uboot(look=True)
    untouched(r)
    return r


LOST = "The saved settings are not in use in this start. They are in /overlay/upper, "


def lose_overlay(r):
    """The volume can be mounted, but not laid over the image. A full one does that now and
    then after a power cut, and always when a file is where overlayfs wants a folder"""
    r.openwrt(job=READY + "rm -rf /overlay/work; echo x >/overlay/work; sync; reboot\n")
    r.wait(None)
    r.uboot()


def story_lost(t):
    """The saved settings are there, and a start does not use them. That has to be seen
    and said, and an upgrade must not throw them away"""
    r = known(t, "lost")
    others, size = foreign(r), t.upgrade.stat().st_size
    ROOT = "echo JOB root in $(sed -n 's/^[^ ]* \\/ overlay .*upperdir=\\([^,]*\\),.*/\\1/p' /proc/mounts)\n"
    MINE = "echo JOB $(cat /etc/mine) $(ls /etc/banner 2>&1)\n"
    lose_overlay(r)
    r.openwrt(job=SLOT + READY + SETTINGS + ROOT + MINE + "boot-guard state | grep settings" + SAYS + "boot-guard status" + SAYS + "slot status\n"
              "sysupgrade -q -b /tmp/b.tgz; tar xzOf /tmp/b.tgz etc/config/system | grep -c \"hostname 'mine'\"" + SAYS +
              f"head -c {size} /dev/vdc >/tmp/fw.bin; o=$(cat {CHIP}/ops)\nfor how in --test '' -F; do sysupgrade $how /tmp/fw.bin" + SAYS + "done\n"
              # the web page asks this first, and offers to go without the settings
              "/usr/libexec/validate_firmware_image /tmp/fw.bin 2>/dev/null | grep -c '\"valid\": true'" + SAYS +
              f"echo JOB $(($(cat {CHIP}/ops) - o)) writes; sync; reboot\n")
    said = job(r)
    is_(r, "the settings are a copy of the saved ones", said[:3], lambda s: s[0] == "overlay ubifs name mine version old" and s[1] == "root in /tmp/root/upper" and s[2].startswith("mine ") and "No such file" in s[2])
    is_(r, "the kernel's log", [l.split("] ", 1)[1] for l in r.log if "mt41p: the saved settings" in l], lambda s: len(s) == 1)
    is_(r, "state and status", said[3:6], lambda s: s[0] == "settings=lost" and s[1].startswith(LOST) and s[2] == "OpenWrt works and stays. If a start fails, stock comes back.")
    is_(r, "the web page has the words", said[6], lambda s: '"state":"committed"' in s and LOST.replace(" ", "") in s)
    is_(r, "a backup made now has the saved settings", said[7], "1")
    is_(r, "sysupgrade, tried only, for real and forced", said[8:], lambda s: [l.split(":")[0] for l in s if not l.startswith(("Image check failed", "verifying "))] ==
        ["The saved settings are not in use in this start, and the upgrade would lose them"] * 3 + ["1", "0 writes"])
    is_(r, "the next bank", r.uboot(), "1")
    r.power_off()

    # without the settings it goes on, and says so
    c = r.copy("lost-without")
    c.uboot(job=CHOOSE)
    c.uboot()
    c.openwrt(job=UPGRADE % (size, "-n"))
    c.wait(None, 600)
    c.uboot(look=True)
    is_(c, "sysupgrade -n: bank 1", bank1(c), "new")
    said = start(c, READY + SETTINGS + ROOT + "reboot\n") and job(c)
    is_(c, "and the new image starts with its own settings", said, ["overlay ubifs name OpenWrt version new", "root in /overlay/upper"])
    stays(c, others)
    real(c, "1")
    c.close()

    # what boot-guard says to do. In this router no large file is in the way, but a small one
    r.uboot(job=CHOOSE)
    r.uboot()
    r.openwrt(job=READY + "rm /overlay/work; sync; reboot\n")
    r.wait(None)
    said = start(r, READY + SETTINGS + ROOT + MINE + "boot-guard status" + SAYS + "sysupgrade --test /dev/vdc" + SAYS + "reboot\n") and job(r)
    is_(r, "put right: the saved settings are back", said[:3], lambda s: s[:2] == ["overlay ubifs name mine version old", "root in /overlay/upper"] and s[2].startswith("mine "))
    is_(r, "status", said[3:4], ["OpenWrt works and stays. If a start fails, stock comes back."])
    stays(r, others)
    real(r, "1")
    return r


def story_settings(t):
    """settings in the volume stay, over restarts, power cuts and damage"""
    r = new_router(t, "settings")
    said = start(r, READY + SETTINGS + NAME % "mine" + "reboot\n") and job(r)
    is_(r, "a new volume", said, ["overlay ubifs name OpenWrt version old"])
    said = start(r, READY + SETTINGS + NAME % "mine2" + "echo JOB cut\nsleep 60\n", "JOB cut")
    r.power_off()
    is_(r, "after a restart", [l for l in r.log if "JOB overlay" in l], ["JOB overlay ubifs name mine version old"])
    said = start(r, READY + SETTINGS + "reboot\n") and job(r)
    is_(r, "after a power cut", said, ["overlay ubifs name mine2 version old"])
    for how, harm in (("filled with nonsense", "ubiupdatevol /dev/ubi0_11 -s 3000000 /dev/urandom\n"),
                      ("half of an update", "echo 1500 >/sys/module/simnand/parameters/cut; ubiupdatevol /dev/ubi0_11 -s 9000000 /dev/urandom\n")):
        r.start("root=/dev/vda init=/vm/uboot-init vm=job vm=look", harm, uboot=True)
        r.wait(None, 200, client=False)
        r.power_off()
        said = start(r, READY + SETTINGS + NAME % "again" + "reboot\n") and job(r)
        is_(r, f"{how}: starts with new settings", said, ["overlay ubifs name OpenWrt version old"])
        is_(r, "and says so", any("the settings cannot be read, starting with new ones" in l for l in r.log), True)
        said = start(r, READY + SETTINGS + "reboot\n") and job(r)
        is_(r, "and keeps them", said, ["overlay ubifs name again version old"])
        untouched(r)
    said = start(r, READY + "firstboot -y; reboot\n") and job(r)
    said = start(r, READY + SETTINGS + "reboot\n") and job(r)
    is_(r, "after a factory reset", said, ["overlay ubifs name OpenWrt version old"])
    r.uboot(look=True)
    untouched(r)
    # stock starts and does not mind the volume; ours reads only from it then
    return r


def story_upgrade(t):
    """sysupgrade, with and without the settings, and what it refuses"""
    r = new_router(t, "upgrade")
    size = t.upgrade.stat().st_size
    # a backup of another router's settings has left its own file there
    foreign = "rm /etc/fw_env.config; echo '/dev/mtd1 0x0 0x4000 0x20000' >/etc/fw_env.config\n"
    start(r, NAME % "mine" + foreign + UPGRADE % (size, "-v"))
    job(r)
    is_(r, "next bank", r.uboot(look=True) and r.flags, "1/1/1")
    is_(r, "bank 1", bank1(r), "new")
    untouched(r)
    said = start(r, READY + SETTINGS + "reboot\n") and job(r)
    is_(r, "the new image keeps the settings", said, ["overlay ubifs name mine version new"])
    # back to the old one, without
    start(r, READY + f"head -c {t.back.stat().st_size} /dev/vdc >/tmp/fw.bin; sysupgrade -n /tmp/fw.bin\n", disk=t.back)
    job(r)
    said = start(r, READY + SETTINGS + "reboot\n") and job(r)
    is_(r, "without the settings", said, ["overlay ubifs name OpenWrt version old"])
    untouched(r)
    bad = f"head -c {size - 3000000} /dev/vdc >/tmp/fw.bin; sysupgrade -F /tmp/fw.bin; echo JOB said $?; reboot\n"
    said = start(r, READY + bad) and job(r)
    is_(r, "a cut off image, forced", said, ["said 1"])
    r.uboot(look=True)
    is_(r, "bank 1 afterwards", bank1(r), "old")
    return r


def upgraded(t, name):
    """a router with settings of its own, and how many writes an upgrade takes"""
    r = new_router(t, name)
    size = t.upgrade.stat().st_size
    start(r, NAME % "mine" + "reboot\n")
    job(r)
    start(r, READY + "echo JOB up; sleep 1; echo o >/proc/sysrq-trigger\n", "JOB up")
    r.power_off()
    r.uboot(look=True)
    # how many writes and erases one takes: count them
    count = r.copy(f"{name}-count")
    start(count, "echo JOB from $(cat /sys/module/simnand/parameters/ops)\n" + UPGRADE % (size, "") +
          "", None)
    # the counter is read in front of every restart by the kernel's own log
    said = job(count)
    total = max(int(l.split("simnand: ")[1].split()[0]) for l in count.log if "simnand: " in l and " writes" in l)
    first = int(said[0].split()[1])
    print(f"      an upgrade takes {total - first} writes and erases", flush=True)
    count.close()
    return r, size, total - first


def cut_upgrade(c, at, size):
    """the power goes away at the <at>th write. Did it get that far?"""
    start(c, READY + f"echo {at} >{CHIP}/cut\n" + UPGRADE.replace(READY, "") % (size, ""), None)
    c.wait("POWER CUT", 300)
    c.power_off()
    return any("POWER CUT" in l for l in c.log)


def story_cuts(t):
    """the power goes away somewhere in an upgrade"""
    r, size, span = upgraded(t, "cuts")
    rnd = random.Random(1)
    # The flags are written at the beginning and at the end, about 130 steps
    # each. In front of the end are the settings.
    places = sorted({*range(2, 240, 17), *range(span - 200, span + 6, 9), *(rnd.randrange(240, span - 200) for _ in range(t.cuts))})
    if t.at:
        places = t.at

    def one(at):
        global failed
        c = r.copy(f"cut-{at}")
        try:
            was_cut = cut_upgrade(c, at, size)
            bank = c.real()["bank"]
            c.uboot(look=True)
            what = bank1(c)
            good = untouched(c) and (bank == "2" and c.flags == "2/-1/-1" or bank == "1" and c.flags == "1/1/0" and what != "half written")
            line = f"bank {bank}, bank 1 holds: {what}"
            if good and bank == "1":
                c.openwrt(job=READY + SETTINGS + "reboot\n")
                good = bool(c.wait(WORKS)) and any("a clean start" in l for l in c.log)
                line += f", {job(c)}"
            if good:
                c.power_off()
                good = c.uboot(look=True) is not None and c.flags in ("2/-1/-1", "1/1/1")
            print(f"{'ok   ' if good else 'FAIL '} cut at {at} of {span}{'' if was_cut else ' (not reached)'}: {line}, flags {c.flags}", flush=True)
            failed |= not good
        except Exception as e:
            print(f"FAIL  cut at {at}: {e}", flush=True)
            failed = True
        c.close()

    with concurrent.futures.ThreadPoolExecutor(t.jobs) as pool:
        list(pool.map(one, places))
    return r


def story_twice(t):
    """the power goes away in an upgrade, and again while the next start mends it"""
    r, size, span = upgraded(t, "twice")

    def one(places):
        global failed
        at, again = places
        c = r.copy(f"twice-{at}-{again}")
        try:
            cut_upgrade(c, at, size)
            c.start(f"root=/dev/vda init=/vm/uboot-init simnand.cut={again}", uboot=True)
            c.wait(None, 120, client=False)
            where = "in U-Boot"
            if "VM bank 1" in "\n".join(c.log):
                where = "in OpenWrt"
                c.openwrt(more=f"simnand.cut={again}")
                c.wait(f"POWER CUT|{WORKS}")
            elif "VM bank" in "\n".join(c.log):
                where = "in stock"
                c.start(f"root=/dev/vda init=/vm/uboot-init vm=look simnand.cut={again}", uboot=True)
                c.wait(None, 120, client=False)
            if not any("POWER CUT" in l for l in c.log):
                where = "nowhere"
            c.power_off()
            bank, what = c.uboot(), bank1(c)
            good = untouched(c) and (bank == "2" and c.flags == "2/-1/-1" or bank == "1" and c.flags == "1/1/0" and what != "half written")
            # and nobody can reach OpenWrt then, or stock stays
            good = c.uboot() == "2" and good
            print(f"{'ok   ' if good else 'FAIL '} cut at {at} of {span}, then at {again} {where}: bank {bank}, bank 1 holds: {what}", flush=True)
            failed |= not good
        except Exception as e:
            print(f"FAIL  cut at {at}, then at {again}: {e}", flush=True)
            failed = True
        c.close()

    with concurrent.futures.ThreadPoolExecutor(t.jobs) as pool:
        list(pool.map(one, [(at, again) for at in (50, 110, 2500, span - 1500, span - 160, span - 60, span) for again in (1, 3, 40, 80, 115)]))
    return r


def story_first_cuts(t):
    """the power goes away while a new image starts and is judged"""
    r = new_router(t, "judge")
    r.uboot()

    def one(at):
        global failed
        c = r.copy(f"judge-{at}")
        try:
            c.openwrt(more=f"simnand.cut={at}")
            line = c.wait("POWER CUT|" + WORKS)
            if "POWER" not in (line or ""):
                time.sleep(20)
            c.power_off()
            bank = c.uboot()
            good = bank == "2" and c.flags == "2/-1/-1" or bank == "1" and c.flags == "1/1/0"
            said = ""
            if good:
                # chosen in stock again, or started again
                c.uboot(job="printf 'active_image 1\\nnew_image 1\\nboot_try 0\\n' | fw_setenv -s -\n") if bank == "2" else None
                c.openwrt(job=READY + SETTINGS + "reboot\n")
                good = bool(c.wait(WORKS))
                said = job(c)
                good = good and said == ["overlay ubifs name OpenWrt version old"]
            print(f"{'ok   ' if good else 'FAIL '} first start, cut at write {at}: {'cut' if line and 'POWER' in line else 'judged first'}, then bank {bank}, then {said}", flush=True)
            failed |= not good
        except Exception as e:
            print(f"FAIL  first start, cut at write {at}: {e}", flush=True)
            failed = True
        c.close()

    with concurrent.futures.ThreadPoolExecutor(t.jobs) as pool:
        list(pool.map(one, [1, 2, 3, 5, 8, 12, 20, 30, 45, 70, 100, 150]))
    return r


def story_mend_cuts(t):
    """Stock has left boot_try=-1, and the power goes while boot-guard puts that right.
    One copy of the environment is marked then, and U-Boot saves nothing. The next
    start has to mend it, and may lose its power there, too. After that nobody can
    reach OpenWrt: stock has to come"""
    r = new_router(t, "mend", flags=(1, 1, -1), volume=False)
    is_(r, "U-Boot with boot_try -1", f"{r.uboot()} {[r.volumes[v] == r.first[v] for v in ('env1', 'env2')]}", "1 [True, True]")
    r.openwrt(more="simnand.cut=60")
    is_(r, "the plug is pulled while the flags are put right", bool(r.wait("POWER CUT", 200, client=False)), True)
    r.power_off()
    is_(r, "a copy is marked, and stays so in U-Boot", f"{r.uboot()} {r.flags} {len(r.marked)}", "1 1/1/-1 1")

    def one(at):
        global failed
        c = r.copy(f"mend-{at}")
        banks = []
        try:
            if at:
                c.openwrt(more=f"simnand.cut={at}")
                c.wait("POWER CUT|this start has to work out", 200, client=False)
                c.power_off()
            cut = any("POWER CUT" in l for l in c.log)
            for _ in range(3):
                banks.append(c.uboot())
                if banks[-1] != "1":
                    break
                c.openwrt(job=UP + "/etc/init.d/uhttpd stop; /etc/init.d/dropbear stop\n")
                c.wait(None, 420, client=False)
            good = banks in (["2"], ["1", "2"]) and not c.marked and (cut or not at or at > 115) and untouched(c)
            print(f"{'ok   ' if good else 'FAIL '} mending cut at write {at}{'' if cut else ' (not cut)'}: then banks {banks}, flags {c.flags}", flush=True)
            failed |= not good
        except Exception as e:
            print(f"FAIL  mending cut at write {at}: {banks} {e}", flush=True)
            failed = True
        c.close()

    with concurrent.futures.ThreadPoolExecutor(t.jobs) as pool:
        list(pool.map(one, [0, 1, 4, 10, 40, 60, 75, 90, 115, 140]))
    return r


def story_lockout(t):
    """a kept setting shuts everybody out of an image that has worked before. That does
    not go back to stock by itself (notes/way-back.md), but pulling the plug does"""
    r = new_router(t, "lockout")
    start(r, READY + "uci set firewall.@zone[0].input=DROP; uci commit firewall; uci set network.lan.ipaddr=10.9.9.1; uci commit network; sync; reboot\n") and job(r)
    is_(r, "the next start is still found good, though nobody can reach it", bool(start(r, "")), True)
    r.power_off()
    is_(r, "the bank after that", r.uboot(), "1")
    r.openwrt()
    r.wait("this start has to work out", 100, client=False)
    r.power_off()
    is_(r, "the plug pulled before it is found good: next bank", r.uboot(), "2")
    return r


def story_hang(t):
    """the flash never answers again, in the first write of boot-guard. Then the watch
    hangs as well, and the second timer has to restart the router"""
    def one(case):
        name, what, was, bank = case
        r = new_router(t, f"hang-{name}", flags=was, volume=False)
        r.uboot()
        r.openwrt(more="simnand.hang=1")
        t0 = time.time()
        try:
            r.wait(None, 700)
            ended = f"it restarts after {time.time() - t0:.0f} s"
        except TimeoutError:
            ended = "nothing in 700 s"
        is_(r, f"while {what}", ended, lambda s: s.startswith("it restarts"))
        is_(r, "it did hang, and only the second timer has restarted it", " ".join(str(sum(w in l for l in r.log)) for w in ("HANGS", "restarting into", "forced restart")), "1 0 1")
        r.stop()
        is_(r, "next bank", r.uboot(), bank)
        untouched(r)
        r.close()

    with concurrent.futures.ThreadPoolExecutor(t.jobs) as pool:
        list(pool.map(one, [("good", "a start is found good", (1, 1, 1), "2"), ("mend", "the flags are put right", (1, 1, -1), "1")]))


def story_healthy(t):
    """nothing restarts a router that is fine: not the second timer either"""
    LATER = "while [ $(cut -d. -f1 /proc/uptime) -lt 430 ]; do sleep 5; done; echo JOB still up, watch: $(ls /tmp/boot-guard.pid 2>/dev/null) end; reboot\n"

    def one(case):
        name, image, ro, do = case
        r = new_router(t, f"healthy-{name}", bank1=image, volume=False)
        r.uboot()
        r.openwrt(ro=ro, job=UP + do + LATER)
        is_(r, f"{name}: after 430 s", job(r, 700), ["still up, watch: end"])
        r.close()

    with concurrent.futures.ThreadPoolExecutor(t.jobs) as pool:
        list(pool.map(one, [("good", "old", False, ""), ("keep", "old", False, "boot-guard keep\n"), ("readonly-keep", "notools", True, "boot-guard keep\n"),
                            ("mark-by-hand", "notools", True, "touch /tmp/boot-guard.keep\n")]))


def story_crash(t):
    """crashes one after the other, with the real log in memory"""
    r = new_router(t, "crash", volume=False)
    start(r, READY + "reboot\n") and job(r)
    for n in 1, 2:
        start(r, READY + "echo c >/proc/sysrq-trigger\n")
        r.wait(None)
        r.uboot(look=True)
        is_(r, f"start {n}, which then crashes", f"{r.flags} {r.mark[-1]}", f"1/1/1 {n - 1}")
    start(r, READY + "reboot\n") and job(r)
    r.uboot(look=True)
    is_(r, "after two crashes", f"{r.flags} {r.mark[-1]}", "1/1/1 2")
    start(r, READY + "echo c >/proc/sysrq-trigger\n") and r.wait(None)
    r.uboot(look=True)
    is_(r, "a restart on purpose ends the count", f"{r.flags} {r.mark[-1]}", "1/1/1 0")
    for n in 1, 2:
        start(r, READY + "echo c >/proc/sysrq-trigger\n") and r.wait(None)
    said = start(r, READY + "boot-guard status | sed 's/^/JOB /'; reboot\n", "OpenWrt crashed 3 times in a row") and job(r)
    is_(r, "third crash", said, [RAM, "The next start is the stock firmware, unless 'boot-guard keep' is given."])
    is_(r, "next bank", r.uboot(), "2")
    return r


def story_slot(t):
    """what the web UI's firmware page asks for, through the router's own rpcd"""
    r = new_router(t, "slot", volume=False)
    start(r, SLOT + "slot status\nslot keepalive\n" + READY + "slot status\nslot keep '{\"dry_run\":false}'\nslot keepalive\nslot revert\n"
          "slot revert '{\"dry_run\":false}'\nsleep 30; echo JOB still here\n", None)
    # with nobody on the LAN the check goes on
    is_(r, "a new image that is judged", r.wait("^JOB ", client=False), lambda s: '"state":"checking"' in s and '"armed":true' in s and '"next_slot":"A"' in s and '"image0_is_valid":1' in s)
    said = job(r)
    is_(r, "more time while it is judged", said.pop(1), lambda s: s.startswith('{"ok":true') and '"armed":true' in s and int(s.split('"remaining":')[1].split("}")[0]) > 190)
    is_(r, "then", said[1], lambda s: '"state":"committed"' in s and '"armed":false' in s and '"default_slot":"B"' in s)
    is_(r, "keep", said[2], lambda s: s.startswith('{"ok":true,"dry_run":false,"output":"OpenWrtstays."'))
    is_(r, "more time", said[3], lambda s: s.startswith('{"ok":false'))
    is_(r, "revert, tried only", said[4], lambda s: s.startswith('{"ok":true,"dry_run":true,') and '"rebooting":false' in s)
    is_(r, "revert", said[5:], lambda s: len(s) == 1 and s[0].startswith('{"ok":true,"dry_run":false,') and '"rebooting":true' in s[0])
    is_(r, "next bank", f"{r.uboot()} {r.flags}", "2 2/2/-1")
    r.uboot(job=CHOOSE)
    r.uboot()
    r.openwrt(ro=True, job=SLOT + "slot status\nslot keep '{\"dry_run\":false}'\nslot keepalive\nslot status\nslot revert '{\"dry_run\":false}'\n")
    said = job(r)
    is_(r, "read-only flash", said[0], lambda s: '"state":"trial"' in s and '"armed":true' in s)
    is_(r, "keep there", said[1], lambda s: s.startswith('{"ok":false') and "Stockcomesback200safterthestart" in s and "Moretime" in s)
    is_(r, "more time there", said[2], lambda s: s.startswith('{"ok":true'))
    is_(r, "then", said[3], lambda s: '"state":"trial"' in s and '"armed":false' in s)
    is_(r, "revert there", said[4], lambda s: '"rebooting":true' in s)
    is_(r, "next bank", r.uboot(), "2")
    return r


def untrue(said, now, failed_start, restarts, whole, can_keep, judged):
    """What the firmware page says and is not so. said: its lines (tests/vm/page.js). now: the
    bank U-Boot starts when the plug is pulled now, failed_start: the one after that when that
    start fails, too. restarts: the router restarts by itself. whole: bank 2 is"""
    fallback = whole and (now == "2" or failed_start == "2")
    facts = [("The stock firmware stays in slot A as the fallback", fallback), ("Slot A, kept as the fallback", whole), ("Not marked valid", not whole),
             ("OpenWrt is the default firmware", now == "1" or judged), ("Default firmware: OpenWrt", now == "1" or judged), ("Default firmware: Stock", now == "2"),
             ("Next start: OpenWrt", now == "1"), ("Next start: Stock", now == "2"), ("Next start: Slot ", False), ("The next restart starts the stock firmware", now == "2"),
             ("the router returns to the stock firmware in", restarts and now == "2"), ("Automatic return to stock: about", restarts and now == "2"),
             ("Automatic return to stock: Off", not restarts), ("nless you keep OpenWrt", can_keep), ("[Keep OpenWrt]", can_keep)]
    return [words for words, so in facts if not so and any(words in line for line in said)]


def story_page(t):
    """The sentences of the firmware page in the states a router can be in, drawn by the
    slot.js of this image, against what the router and its real U-Boot then do"""
    good = known(t, "page")
    plain = new_router(t, "page-plain", bank1="notools", volume=False)
    plain.uboot()
    noway = new_router(t, "page-minus", flags=(1, 1, -1), bank1="notools", volume=False)
    noway.uboot()
    new = new_router(t, "page-first")
    new.uboot()
    slot = t.work / "base/www/luci-static/resources/cortex/slot.js"
    DEAF = "/etc/init.d/uhttpd stop; /etc/init.d/dropbear stop\n"
    WRONG = f"echo 1 >{CHIP}/wrong; echo x >/root/x; sync; while [ $(cat /sys/class/ubi/ubi0/ro_mode) = 0 ]; do sleep 1; done; echo 0 >{CHIP}/wrong\n"
    KEEP = ["nless you keep OpenWrt", "[Keep OpenWrt]"]
    # name, router, before the start, how it starts, what is done, the state, what the note has to
    # say, and what the page says and is not so: slot.js is the parent's (notes/way-back.md)
    cases = [("good", good, None, {}, READY, "committed", None, []),
             ("judged", good, None, {}, DEAF + "boot-guard run >/dev/null 2>&1 &\nuntil boot-guard state | xargs | grep 'next=2 .*watch=1' >/dev/null; do sleep 1; done\n", "committed", None, []),
             ("new", new, None, {}, DEAF + "sleep 5\n", "checking", None, []),
             ("held", good, None, {"more": missed}, READY, "trial", ODD, KEEP),
             ("held-new", new, None, {"more": missed}, "", "trial", ODD, KEEP),
             ("broken", good, lambda c: c.lose(3, 9), {}, READY, "unknown", "The stock firmware in bank 2 is not whole: ", []),
             ("broken-a", plain, lambda c: c.lose(3, 9), {}, "boot-guard stock >/dev/null 2>&1\n", "unknown", "Do not restart and do not pull the plug", ["Default firmware: OpenWrt", "Next start: Slot "]),
             ("error", good, None, {}, READY + WRONG, "unknown", ERROR, []),
             ("lost", good, lose_overlay, {}, READY, "committed", LOST, []),
             ("ro", plain, None, {"ro": True}, "", "trial", "Stock comes back 200 s after the start", KEEP),
             ("ro-kept", plain, None, {"ro": True}, "boot-guard keep >/dev/null\n", "trial", "OpenWrt stays until the next restart. The next start is the stock firmware.", KEEP),
             ("ro-odd", plain, None, {"ro": True, "more": missed}, "", "trial", "Something on the flash was odd at this start (dmesg | grep 'not clean'). This image writes nothing there anyway.", KEEP),
             ("ro-minus", noway, None, {"ro": True}, "", "unknown", "Every start is OpenWrt, and this image cannot change that.", ["Automatic return to stock: about"])]

    def one(case):
        global failed
        name, of, harm, how, do, state, words, known_gaps = case
        c = of.copy(f"page-{name}")
        try:
            if harm:
                harm(c)
            c.openwrt(**{k: v(c) if callable(v) else v for k, v in how.items()}, job="while ! ubus list | grep g2425g.slot >/dev/null; do sleep 1; done\n" + do +
                      "ubus call g2425g.slot status | tr -d '\\n\\t' | sed 's/^/PAGE /'; echo; sync; echo JOB page\nwhile [ $(cut -d. -f1 /proc/uptime) -lt 235 ]; do sleep 2; done; echo JOB still up\nsleep 100\n")
            assert c.wait("JOB page", client=name != "new"), "no page"
            restarts = name != "judged" and not c.wait("JOB still up", client=name != "new")
            c.power_off()
            answer = [l[5:] for l in c.log if l.startswith("PAGE ")][0]
            file = t.work / f"page-{name}.json"
            file.write_text(answer)
            said = subprocess.run(["gjs", str(vm.HERE / "page.js"), str(slot), str(file)], check=True, stdout=subprocess.PIPE, text=True).stdout.splitlines()
            data, whole = vm.json.loads(answer), "broken" not in name
            now, then = c.real()["bank"], c.real()["bank"]
            facts = f"the plug pulled now: bank {now}, and once more: {then}, {'restarts' if restarts else 'does not restart'} by itself"
            print("".join(f"      {c.name}: {l}\n" for l in said + [f"note: {' / '.join((data.get('note') or 'none').splitlines())}", facts]), end="", flush=True)
            is_(c, "state", data["state"], state)
            is_(c, "what the page says and is not so", sorted(untrue(said, now, then, restarts, whole, data.get("can_keep", True), name == "judged")), sorted(known_gaps))
            is_(c, "the note", data.get("note"), lambda n: n is None if words is None else words in (n or ""))
            is_(c, "it promises stock where it does not come", [l for l in said if "tock firmware" in l and "tock firmware: Not marked valid" not in l] if not whole else [], [])
        except Exception as e:
            print(f"FAIL  {c.name}: {type(e).__name__} {e}", flush=True)
            failed = True
        c.close()

    with concurrent.futures.ThreadPoolExecutor(t.jobs) as pool:
        list(pool.map(one, cases))
    for r in plain, noway, new:
        r.close()
    return good


def story_env(t):
    """the plug pulled while the flags are written, at every place"""
    r = new_router(t, "env", volume=False)
    write = flags(1, 1, 0)
    ends, marked = {}, None
    for at in 1, 4, 8, 12, 40, 90, 105, 110, 115, 120, 125, 130, 140, 160:
        c = r.copy(f"env-{at}")
        c.start("root=/dev/vda init=/vm/uboot-init vm=job vm=look", f"echo {at} >{CHIP}/cut\n{write}", uboot=True)
        c.wait(None, 120, client=False)
        c.power_off()
        c.start("root=/dev/vda init=/vm/uboot-init vm=job", "for i in 0 1; do echo VM marked $i $(cat /sys/class/ubi/ubi0_$i/upd_marker) $(fw_printenv -n boot_try 2>&1 | tr -d ' '); done\n", uboot=True)
        c.wait(None, 120, client=False)
        text = "\n".join(c.log)
        bank = text.split("VM bank ")[1].split()[0]
        ends.setdefault((bank, "marked" if "VM marked 0 1" in text or "VM marked 1 1" in text else "whole"), []).append(at)
        if "VM marked 0 1" in text or "VM marked 1 1" in text:
            marked = at, 0 if "VM marked 0 1" in text else 1
            assert "Cannotget" in text, text
        c.close()
    is_(r, "bank after a cut at", ends, lambda e: {k[0] for k in e} == {"1", "2"} and any(k[1] == "marked" for k in e))
    if marked:
        # what notes/way-back.md says about it
        r.start("root=/dev/vda init=/vm/uboot-init vm=job vm=look", f"echo {marked[0]} >{CHIP}/cut\n{write}", uboot=True)
        r.wait(None, 120, client=False)
        r.power_off()
        r.uboot(job=f"cat /dev/ubi0_{1 - marked[1]} > /tmp/env && ubiupdatevol /dev/ubi0_{marked[1]} /tmp/env\necho VM repaired $(fw_printenv -n boot_try) $(cat /sys/class/ubi/ubi0_{marked[1]}/upd_marker)\n")
        is_(r, "a copy cut short, repaired by hand", [l for l in r.log if "repaired" in l], ["VM repaired 1 0"])
    return r


def story_stock(t):
    """back to stock by hand, the volume made from there, and a router nobody can reach"""
    r = new_router(t, "stock", volume=False)
    start(r, READY + "boot-guard stock\n")
    r.wait(None)
    is_(r, "boot-guard stock: next bank", f"{r.uboot()} {r.flags}", "2 2/2/-1")
    # the tool, over SSH, against bank 2
    r.openwrt(bank=2, job="while ! pidof dropbear >/dev/null; do sleep 1; done; sleep 3; echo JOB up\n")
    r.wait("JOB up")
    ssh = pathlib.Path(t.work / "router")
    ssh.write_text(f"#!/bin/sh\nexec ssh -F none -q -i {t.key} -p {r.ssh} -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@127.0.0.1 \"$1\"\n")
    ssh.chmod(0o755)
    for wanted in "Done. The other volumes are as before.", "STOP: there is a volume rootfs_data already":
        out = subprocess.run([str(vm.TOP / "tools/make-settings-volume.sh")], env={"PATH": "/usr/bin:/bin", "ROUTER": str(ssh)},
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True).stdout.splitlines()
        is_(r, "make-settings-volume.sh", out[-1].split(" ", 1)[1] if out else out, wanted)
    r.power_off()
    untouched(r)
    # choosing OpenWrt by hand, as in notes/way-back.md: not before stock has started
    choose = note("boot_complete ] && printf")
    r.uboot()
    r.openwrt(bank=2, job=UP + choose + "sleep 5; echo JOB $(fw_printenv -n active_image); echo 60 >/var/run/boot_complete\n" + choose)
    is_(r, "OpenWrt chosen by hand: too early", job(r), ["2"])
    start(r, READY + SETTINGS + "/etc/init.d/dropbear disable; /etc/init.d/uhttpd disable; reboot\n") and job(r)
    is_(r, "the volume is used", [l for l in r.log if "JOB overlay" in l], ["JOB overlay ubifs name OpenWrt version old"])
    start(r, "", "not reachable for 200 s: restarting into the stock firmware")
    r.wait(None)
    is_(r, "no web server and no SSH: next bank", r.uboot(), "2")
    # what notes/way-back.md says about it
    r.uboot(job=note("= rootfs_data ]") + CHOOSE)
    untouched(r)
    said = start(r, READY + SETTINGS + "reboot\n") and job(r)
    is_(r, "after the volume was emptied from stock", said, ["overlay ubifs name OpenWrt version old"])
    return r


def note(what):
    """the commands in notes/way-back.md with this in them"""
    blocks = (vm.TOP / "notes/way-back.md").read_text().split("```\n")[1::2]
    found = [b for b in blocks if what in b]
    assert len(found) == 1, (what, found)
    return found[0]


def story_cost(t):
    """what it costs that UBI reads every header twice and every write once more, in pages
    of 2 KiB. Only prints"""
    r = new_router(t, "cost")
    start(r, READY + f"""sleep 5
        zero() {{ sync; sleep 3; R=$(cat {CHIP}/reads) W=$(cat {CHIP}/ops); }}
        says() {{ sync; sleep 3; echo "JOB $*: $(($(cat {CHIP}/reads) - R)) read, $(($(cat {CHIP}/ops) - W)) written or erased"; }}
        R=0 W=0; says the start
        zero; uci set system.@system[0].hostname=x; uci commit system; says one setting
        zero; head -c 4000000 /dev/urandom >/root/x; says a file of 4 MB
        zero; boot-guard keep; says the boot flags
        head -c 3600000 /dev/urandom >/tmp/x; zero; ubiupdatevol /dev/ubi0_2 /tmp/x; says boot1
        rm /root/x; reboot\n""", None)
    for line in job(r):
        print(f"      {line}", flush=True)
    return r


# they run several routers at a time by themselves
WIDE = "hang", "healthy", "misread", "scrub", "numbers", "page", "envreads", "random", "cuts", "twice", "first_cuts", "mend_cuts"


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    for name in "rootfs", "itb", "zimage", "qemu", "fwtool", "fw-printenv", "uboot":
        p.add_argument(f"--{name}", required=name != "fw-printenv", type=lambda f: pathlib.Path(f).resolve())
    p.add_argument("--work", type=pathlib.Path)
    p.add_argument("--jobs", type=int, default=4)
    p.add_argument("--cuts", type=int, default=20, help="cuts at random places, besides those in the flags")
    p.add_argument("--at", type=int, nargs="*", help="only these, for the story cuts")
    p.add_argument("--only", nargs="*", help="only these cases, for the story misread")
    p.add_argument("--cases", type=int, default=300, help="how many, for the story random")
    p.add_argument("--seed", type=int, default=1, help="the first of them")
    p.add_argument("story", nargs="*")
    a = p.parse_args()
    all_ = {k[6:]: v for k, v in globals().items() if k.startswith("story_")}
    with tempfile.TemporaryDirectory() as tmp:
        work = a.work or pathlib.Path(tmp)
        work.mkdir(parents=True, exist_ok=True)
        t = vm.Tools(work.resolve(), a.rootfs, a.itb, a.fwtool, a.fw_printenv, a.zimage, a.qemu, a.uboot)
        t.jobs, t.cuts, t.at, t.only, t.cases, t.seed = a.jobs, a.cuts, a.at, a.only, a.cases, a.seed

        def run(name):
            global failed
            r = None
            try:
                r = all_[name](t)
            except Exception:
                print(f"FAIL  {name}: {traceback.format_exc()}", flush=True)
                failed = True
            if r:
                r.close()

        names = a.story or list(all_)
        with concurrent.futures.ThreadPoolExecutor(a.jobs) as pool:
            list(pool.map(run, [n for n in names if n not in WIDE]))
        for name in names:
            if name in WIDE:
                run(name)
        shutil.rmtree(t.shm)
    print("SOMETHING IS WRONG." if failed else "The flash code did right in every case.")
    return failed


if __name__ == "__main__":
    sys.exit(main())
