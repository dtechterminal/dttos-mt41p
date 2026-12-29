#!/usr/bin/env -S python3 -I
"""For tests/phone-vm.sh: starts the emulated router and looks at what it did.

The chip's registers are a file of memory that QEMU shows to the kernel: they keep
what is written. The line chip itself is played inside the kernel, see chip.h. The
cases of "init" ask for trouble by their names.

usage: vm.py <qemu-system-arm> <directory with Image, board.dtb, initrd, start.bin, DXS_FW.bin> [more for qemu]
"""
import ctypes
import mmap
import re
import struct
import subprocess
import sys
import time
import zlib

BASE, SIZE = 0x1f000000, 16 << 20
GPIO_DATA, GPIO_PWM = 0x1fbf0204, 0x1fbf0268
PCM_GROUPS, PIN_GROUPS = 0x1fa20214, 0x1fa20218
# commands: the mode of a line (bits 16-23: 0 off, 1 rings, 2 standby, 3 active, 6 calibrates),
# the settings of its converter (bits 20-23: the hardware, 2 is IB12), the chip as a whole
# (bit 1: the charge pump that drives the converter)
MODE, CONVERTER, CHIP = r"w 010[01]0704", r"w 01000c08", r"w 0600e804"

qemu, where, extra = sys.argv[1], sys.argv[2], sys.argv[3:]
regs = open(where + "/regs", "w+b")
regs.truncate(SIZE)
mem = (ctypes.c_uint32 * (SIZE // 4)).from_buffer(mmap.mmap(regs.fileno(), SIZE))


def rd(a):
    return mem[(a - BASE) >> 2]


def wr(a, v):
    mem[(a - BASE) >> 2] = v


def flip(a, bit):
    return lambda: wr(a, rd(a) ^ 1 << bit)


# case: what goes wrong while the voltage is on, and what puts it right
trouble = {
    "the pin goes low": flip(GPIO_DATA, 16),
    "the pin group pcm2 goes on": flip(PCM_GROUPS, 13),
    "the pin group pcm_spi goes on": flip(PCM_GROUPS, 16),
    "the pin group pon goes on": flip(PIN_GROUPS, 0),
    "the PWM takes the pin": flip(GPIO_PWM, 0),
    "the WiFi button is pressed": flip(GPIO_DATA, 27),
}

LINE = re.compile(r"^(?:= (CASE|AGAIN|REGISTERS)(?: (.*?))?|.*VOLTAGE IS ON.*)\r?\n", re.M)

# RAM as on the router from 0x80000000: this machine has it from 0x40000000 on.
# What the router had in its registers on 2026-12-28 under DTTOS (tests/fibre-rx.sh)
before = {GPIO_DATA: 0x0f73ffdf, 0x1fbf0214: 0x00010c12, 0x1fbf0220: 1, GPIO_PWM: 0, 0x1fa20210: 0, PCM_GROUPS: 0,
          PIN_GROUPS: 0, 0x1fa20224: 0, 0x1fa20254: 0x0008df0e, 0x1fb00830: 0, 0x1fb00834: 0}
for a, v in before.items():
    wr(a, v)

log = where + "/serial.log"
open(log, "w").close()
load = lambda what: ["-device", "loader," + what]
vm = subprocess.Popen(
    [qemu, *extra, "-M", "virt,highmem=off,gic-version=3", "-cpu", "cortex-a7", "-smp", "2", "-m", "1536", "-nic", "none",
     "-display", "none", "-monitor", "none", "-no-reboot",
     "-object", "memory-backend-file,id=regs,share=on,mem-path=%s/regs,size=16M" % where,
     "-device", "ivshmem-plain,memdev=regs,addr=1.0",
     "-chardev", "file,id=serial,path=" + log, "-device", "pci-serial,chardev=serial,addr=2.0",
     *load("file=%s/Image,addr=0x80208000,force-raw=on" % where),
     *load("file=%s/board.dtb,addr=0x90100000,force-raw=on" % where),
     *load("file=%s/initrd,addr=0x91000000,force-raw=on" % where),
     *load("file=%s/start.bin,addr=0x90000000,force-raw=on" % where),
     *load("addr=0x90000000,cpu-num=0")], stdin=subprocess.DEVNULL)
started, seen, case, after, held = time.time(), 0, None, {}, True
while vm.poll() is None:
    time.sleep(0.02)
    if case is None:                                    # nobody asked for trouble
        held &= bool(rd(GPIO_DATA) >> 16 & 1) and not rd(PCM_GROUPS) & 0x12000 and not rd(PIN_GROUPS) & 1
    text = open(log, errors="replace").read()
    for m in LINE.finditer(text, seen):
        seen = m.end()
        if m[1] == "CASE":
            case = trouble.get(m[2])
        elif m[1] == "AGAIN":
            case()
            case = None
        elif m[1] == "REGISTERS":
            after = {a: rd(a) for a in [*before, 0x1fa201d0, 0x1fa20264, 0x1fa202d0, 0x1fb00094, 0x1fbd0000]}
        elif case:
            case()
    if time.time() - started > 3600:
        vm.kill()
        print("FAIL: it takes too long")

text = open(log, errors="replace").read().replace("\r", "")
bad = re.findall(r"^= (FAIL.*)", text, re.M)
good = re.findall(r"^= OK", text, re.M)
if not held:
    bad.append("FAIL a register of the laser's pin changed")
want = {**before, PCM_GROUPS: 0x1100, 0x1fa201d0: 0xc01, 0x1fa20264: 0, 0x1fa202d0: 0x5681ecd4, 0x1fb00094: 5,
        0x1fbd0000: after.get(0x1fbd0000)}
if not after:
    bad.append("FAIL nobody looked at the registers after the steps")
for a, v in after.items():
    if (v & ~1 if a == 0x1fa202d0 else v) != want[a]:    # its lowest bit is turned round each time
        bad.append("FAIL register %#x is %#x, wanted %#x" % (a, v, want[a]))

# --- what the chip was told -----------------------------------------------------
told = {}
for step, line in re.findall(r"^= CHIP (\S+) (.*)", text, re.M):
    told.setdefault(step, []).append(line)


def words(step, command, shift, mask):
    """a field of the first word of every such command in that step"""
    return [int(x.split()[2], 16) >> shift & mask for x in told.get(step, []) if re.match(command, x)]


def check(what, ok):
    if not ok:
        bad.append("FAIL " + what)


for step in "identity", "firmware", "start":
    check(step + ": the line gets another mode than off", set(words(step, MODE, 16, 0xff)) == {0})
    check(step + ": the charge pump goes on", 1 not in words(step, CHIP, 1, 1))
    check(step + ": the chip gets settings of the line",
          not [x for x in told.get(step, []) if re.match("w 01", x) and not re.match(MODE, x)])
check("identity: the chip gets a firmware", "firmware" not in " ".join(told.get("identity", ["firmware"])))
for step in "calibrate", "feed", "hook", "ring":
    check(step + ": the converter is not IB12", words(step, CONVERTER, 20, 15) == [2])
    pump = [i for i, x in enumerate(told.get(step, [])) if re.match(CHIP, x) and int(x.split()[2], 16) & 2]
    settings = [i for i, x in enumerate(told.get(step, [])) if re.match(CONVERTER, x)]
    check(step + ": the converter starts without its settings", pump and settings and settings[0] < pump[0])
    check(step + ": the line does not end off", (words(step, MODE, 16, 0xff) or [9])[-1] == 0)
check("calibrate: more than that", set(words("calibrate", MODE, 16, 0xff)) == {0, 6})
check("feed: it rings", set(words("feed", MODE, 16, 0xff)) == {0, 2, 6})
check("ring: it does not ring", 1 in words("ring", MODE, 16, 0xff))
# else these cases show nothing: the last order the chip took left the voltage on
for step in "dead1", "dead3", "dead15", "down", "skips":
    check(step + ": the chip was told to switch the line off", (words(step, MODE, 16, 0xff) or [0])[-1] != 0)
for step in "killed", "stopped":
    check(step + ": the line does not end off", (words(step, MODE, 16, 0xff) or [9])[-1] == 0)

# the part of the file for the chip with one line, as its header says, without its end mark
fw = open(where + "/DXS_FW.bin", "rb").read()
at, size = struct.unpack(">2I", fw[28:36])
part = fw[44 + at:44 + at + size - 24]
check("the chip got another firmware than the file's part for it",
      "firmware %d bytes crc32 %08x" % (len(part), zlib.crc32(part)) in told.get("firmware", []))
if "= END" not in text:
    bad.append("FAIL it did not come to its end")
print("\n".join(bad + ["%d good, %d bad" % (len(good), len(bad))]))
sys.exit(bool(bad))
