#!/usr/bin/env -S python3 -I
"""For tests/fibre-vm.sh: starts the emulated router and plays its hardware.

The chip's registers are a file of memory that QEMU shows to the kernel. This
script answers for the bus with the optics chip on it and clears the MAC's
interrupt status. All other registers just keep what is written. The cases of
"init" ask for trouble by their names.

usage: vm.py <qemu-system-arm> <directory with Image, board.dtb, initrd, start.bin> [-L <qemu's data>]
"""
import ctypes
import mmap
import re
import subprocess
import sys
import time

BASE, SIZE = 0x1f000000, 16 << 20
SIF = 0x1fbf8000
GPIO_DATA, GPIO_PWM, PIN_GROUPS = 0x1fbf0204, 0x1fbf0268, 0x1fa20218
GPIO_SSR = 0x1fb00860
MAC = 0x1fb64000
PHY = 0x1faf0000

qemu, where, extra = sys.argv[1], sys.argv[2], sys.argv[3:]
regs = open(where + "/regs", "w+b")
regs.truncate(SIZE)
mem = (ctypes.c_uint32 * (SIZE // 4)).from_buffer(mmap.mmap(regs.fileno(), SIZE))


def rd(a):
    return mem[(a - BASE) >> 2]


def wr(a, v):
    mem[(a - BASE) >> 2] = v


class Optics:
    """An EN7571 as far as its receive-only driver looks, with made-up values."""

    def __init__(self):
        self.reg = bytearray([0xa1]) * 0x400
        for a, v in {0x24: 0xa1, 0x25: 0xa1, 0x15: 0xa1, 0x44: 10, 0x170: 3, 0x15c: 3, 0x169: 0, 0x229: 0xa0}.items():
            self.reg[a] = v
        self.reg[0x13c:0x140] = self.reg[0x14c:0x150] = bytes(4)
        self.reg[0x24] &= 0xe1
        self.reg[0x25] &= 0xb3
        self.reg[0x15] &= 0xaf
        self.light, self.there, self.written, self.ptr = 0, True, set(), 0
        self.bias_stays = False                         # it does not take that switch-off

    def put(self, a, v):
        g = self.reg
        g[a] = v
        self.written.add(a)
        if a == 0x159 and v & 0x10:                     # the ADC takes a sample
            mux = g[0x24] & 0x1e
            v = 160 if g[0x25] & 0x4c == 0x4c else {6: 322, 8: 254, 2: 300 if g[0x15] & 0x40 else 320}.get(
                mux, 302 if g[0x14] & 0x10 else 0)
            g[0x154:0x156] = v.to_bytes(2, "little")
        if a == 0x203 and v & 0x80:                     # the light's average
            n = max(300 - self.light // [1, 4, 16, 64, 128, 256, 256, 256][g[0x16] & 7], 0) * 1024
            g[0x200:0x203] = (n | 0x800000).to_bytes(3, "little")
            g[0x203] &= 0x7f


chip = Optics()
bus = {"address": False, "n": 0, "hi": 0}


def play_bus():
    """One command of the bus controller, when there is one"""
    if rd(MAC + 8):
        wr(MAC + 8, 0)                                  # writing a 1 clears
    c = rd(SIF + 0x44)
    if not c & 1:
        return
    op, n, ack = c >> 4 & 7, (c >> 8 & 7) + 1, 0
    data = rd(SIF + 0x50).to_bytes(4, "little") + rd(SIF + 0x54).to_bytes(4, "little")
    if op == 1:                                         # start: an address follows
        bus["address"] = True
    elif op == 2 and bus["address"]:
        bus["address"], bus["n"] = False, 0
        ack = int(data[0] >> 1 == 0x70 and chip.there)
    elif op == 2:                                       # register number, then values
        for b in data[:n]:
            if bus["n"] == 0:
                bus["hi"] = b
            elif bus["n"] == 1:
                chip.ptr = bus["hi"] << 8 | b
            elif chip.bias_stays and chip.ptr == 0x31 and not b & 1:
                n = 0                                   # no answer
            else:
                chip.put(chip.ptr, b)
                chip.ptr += 1
            bus["n"] += 1
        ack = (1 << n) - 1
    elif op in (4, 5):
        out = bytes(chip.reg[chip.ptr:chip.ptr + n]).ljust(8, b"\0")
        chip.ptr += n
        wr(SIF + 0x50, int.from_bytes(out[:4], "little"))
        wr(SIF + 0x54, int.from_bytes(out[4:], "little"))
    wr(SIF + 0x44, c & ~0xff0001 | ack << 16)


def phy(state, los):
    """what the PHY says. The bits beside LOS say the opposite."""
    wr(PHY + 0x130, state << 18)
    wr(PHY + 0x5e0, 1 if los else 0xfffffffe)


def light(on, state=6, los=0):
    """light at the optics chip; what the PHY makes of it"""
    chip.light = 5000 if on else 0
    chip.reg[0x133] = 0xa0 | (not on)
    phy(state if on else 0, los or not on)


def alive_again():
    if rd(GPIO_SSR) != 0xdeadbeef:
        wrong.append("FAIL a dead register was written back")
    wr(GPIO_SSR, 0)


def bias(there, stays):
    chip.there, chip.bias_stays = there, stays


def power_cut():
    if not chip.reg[0x31] & 1:
        wrong.append("FAIL the bias was off, the case shows nothing")
    chip.reg[0x31] &= 0xfe
    bias(True, False)


wrong = []
# case: when, what goes wrong, how it is put right. "" is at once.
trouble = {
    "light later": ("NOW the fibre", lambda: light(True), lambda: light(False)),
    "the pin goes low": ("watching for", lambda: wr(GPIO_DATA, 0), lambda: wr(GPIO_DATA, 1 << 16)),
    "the pin group goes on": ("watching for", lambda: wr(PIN_GROUPS, 1), lambda: wr(PIN_GROUPS, 0)),
    "the PWM takes the pin": ("watching for", lambda: wr(GPIO_PWM, 1), lambda: wr(GPIO_PWM, 0)),
    "light, but the signal wire is not there": ("NOW the fibre", lambda: light(True, 3, 1), lambda: light(False)),
    "light, the wire turned round, no lock": ("NOW the fibre", lambda: light(True, 3), lambda: light(False)),
    "the fibre is still in": ("", lambda: light(True), lambda: light(False)),
    "light and other trouble": ("watching for", lambda: (light(True), chip.put(0x13e, 5)),
                                lambda: (light(False), chip.put(0x13e, 0))),
    "the chip is gone while the bias is on": ("watching for", lambda: bias(False, False), power_cut),
    "the chip does not take the switch-off": ("watching for", lambda: bias(True, True), power_cut),
    # as the router was on 2026-12-28 without a fibre: the PHY says "signal, not ready"
    "dark, and the PHY says there is a signal": ("", lambda: phy(2, 0), lambda: light(False)),
    "resets in the dark": ("", lambda: phy(2, 0), lambda: light(False)),
    "resets in the dark, and light comes": ("watching for", lambda: light(True, 2), lambda: light(False)),
    "light, and the PHY does not lock": ("NOW the fibre", lambda: light(True, 2), lambda: light(False)),
    "a burst is counted": ("watching for", lambda: wr(MAC + 0x310, 1), lambda: wr(MAC + 0x310, 0)),
    "a burst is counted without the MAC": ("watching for", lambda: wr(PHY + 0x438, 1), lambda: wr(PHY + 0x438, 0)),
    "0x1fb00860 is not there": ("", lambda: wr(GPIO_SSR, 0xdeadbeef), alive_again),
    "the laser's DAC is not 0": ("", lambda: chip.put(0x13e, 5), lambda: chip.put(0x13e, 0)),
    "no chip on the bus": ("", lambda: setattr(chip, "there", False), lambda: setattr(chip, "there", True)),
}

# what U-Boot leaves: pin 16 an input that reads high, a 25 MHz crystal, resets
for a, v in {GPIO_DATA: 1 << 16, 0x1fa20254: 1 << 19, 0x1fa20210: 3, 0x1fa20214: 0x2000, 0x1fb00070: 1,
             0x1fb00830: 1, 0x1fb00834: 1 << 31}.items():
    wr(a, v)
light(False)

log = where + "/serial.log"
open(log, "w").close()
load = lambda what: ["-device", "loader," + what]
vm = subprocess.Popen(
    [qemu, *extra, "-M", "virt,highmem=off,gic-version=3", "-cpu", "cortex-a7", "-smp", "2", "-m", "512",
     "-nic", "none", "-display", "none", "-monitor", "none", "-no-reboot",
     "-object", "memory-backend-file,id=regs,share=on,mem-path=%s/regs,size=16M" % where,
     "-device", "ivshmem-plain,memdev=regs,addr=1.0",
     "-chardev", "file,id=serial,path=" + log, "-device", "pci-serial,chardev=serial,addr=2.0",
     *load("file=%s/Image,addr=0x40208000,force-raw=on" % where),
     *load("file=%s/board.dtb,addr=0x50100000,force-raw=on" % where),
     *load("file=%s/initrd,addr=0x51000000,force-raw=on" % where),
     *load("file=%s/start.bin,addr=0x50000000,force-raw=on" % where),
     *load("addr=0x50000000,cpu-num=0")], stdin=subprocess.DEVNULL)
started, looked, seen, case, wait = time.time(), 0, 0, None, None
while vm.poll() is None:
    for _ in range(200):
        play_bus()
    if time.time() - looked < 0.05:
        continue
    looked = time.time()
    wr(PHY + 0x424, rd(PHY + 0x424) & ~0xc)             # commands for the send counters: they do not stay
    if chip.light:                                      # frames arrive
        for a in PHY + 0x250, MAC + 0x358:
            wr(a, rd(a) + 400)
    text = open(log, errors="replace").read()
    while True:
        # the next line for us, or what this case waits for
        m = re.compile(r"^= (CASE|AGAIN)(?: (.*?))?\r?\n" + ("|" + wait if wait else ""), re.M).search(text, seen)
        if not m:
            break
        seen = m.end()
        if m[1] == "CASE":
            case, wait = trouble.get(m[2]), None
            if case and case[0]:
                wait = case[0]
            elif case:
                case[1]()
        elif m[1] == "AGAIN":
            case[2]()
            wait = None
        else:
            case[1]()
            wait = None
    if time.time() - started > 2400:
        vm.kill()
        print("FAIL: it takes too long")

text = open(log, errors="replace").read().replace("\r", "")
bad = wrong + re.findall(r"^= (FAIL.*)", text, re.M)
good = re.findall(r"^= OK", text, re.M)
# the receiving half: ADC, photodiode bias, light and no-light detector
allowed = {0x14, 0x15, 0x16, 0x24, 0x25, 0x26, 0x27, 0x30, 0x31, 0x32, 0x46, 0x11c, 0x11d, 0x11e, 0x11f, 0x120, 0x121,
           0x159, 0x203, 0x13e}                         # 0x13e: this script's own
if chip.written - allowed:
    bad.append("FAIL written to the optics chip: " + " ".join("%03x" % a for a in sorted(chip.written - allowed)))
if "= END" not in text:
    bad.append("FAIL it did not come to its end")
for what in ("LOS 0, state 6, ready 1, sync 1", "SYNC, and the frames count up", "NO SYNC with the fibre",
             "LOS 1, state 3, ready 0, sync 0", "LOS 0, state 3, ready 0, sync 0", "unload i2c_dev",
             "LIGHT ARRIVES", "LIGHT ARRIVES, too", "BUG: made up by the test", "not be loaded: i2c_dev",
             "STOP: /tmp is full"):
    if what not in text:
        bad.append("FAIL never said: " + what)
print("\n".join(bad + ["%d good, %d bad" % (len(good), len(bad))]))
sys.exit(bool(bad))
