#!/usr/bin/env python3
"""Start an MT41P image with the router's own U-Boot, on the PC.

  tests/uboot-start.py [--config NAME] <u-boot partition from a backup> <boot.itb> [<device tree out>]
  tests/uboot-start.py --flags <u-boot partition> <env volume from a backup>

This router has no serial port to look at, and when U-Boot does not like an
image it just restarts. So this runs U-Boot in an emulator (python-unicorn),
prints what it says and passes when it jumps to the image. The chip is mostly
missing: registers answer 0, there is no flash and no network. The image is put
where "ubi read" would have put it, the boot commands are U-Boot's own.

It says nothing about whether the kernel then runs. NAME is the configuration
to ask for: en7523-sutlej is what U-Boot takes when it has lost its environment.

--flags runs the script that picks the bank ("fallback_check" in the saved
environment) with every setting of the boot flags, and prints what U-Boot makes
of them, for tests/bank-model.sh:
  <active_image> <new_image> <boot_try>: <the three afterwards> <saved or kept>, or "stops"
"""
import argparse
import lzma
import struct
import sys

import unicorn as uni
from unicorn import arm_const as arm

BASE = 0x81E00000       # where U-Boot is linked to run
IMAGE = 0x81800000      # kernel_addr in its environment
RAM, RAM_SIZE = 0x80000000, 0x20000000
UART = 0x1FBF0000
SECONDS = 60


def unpack(partition):
    """The unpacked U-Boot, and where its built-in environment begins."""
    at = -1
    while True:
        at = partition.find(b"\x5d\x00\x00", at + 1)
        if at < 0:
            sys.exit("no U-Boot in this file")
        try:
            code = lzma.LZMADecompressor(format=lzma.FORMAT_ALONE).decompress(partition[at:])
        except lzma.LZMAError:
            continue
        if b"\0bootcmd=" in code:
            return bytearray(code), code.rindex(b"\0bootdelay=", 0, code.index(b"\0bootcmd=")) + 1


def with_image(partition, config):
    """U-Boot with our two changes to its built-in commands."""
    code, _ = unpack(partition)

    def put(old, new):
        assert old in code and len(new) <= len(old)
        i = code.index(old)
        code[i:i + len(old)] = new.ljust(len(old))

    start = code.index(b"\0bootcmd=") + 9
    put(bytes(code[start:code.index(0, start)]), b"run bootcmd_proper")
    put(b"run set_rootfs_args\n  ubi read ${kernel_addr} boot${active_image}\n",
        b"env set boardid %s; true\n" % config.encode())
    return bytes(code)


def with_flags(partition, volume):
    """U-Boot that runs the saved fallback_check with all flags, and saves nothing."""
    code, at = unpack(partition)
    end = code.index(b"\0\0", at) + 2
    check = next(v for v in volume[5:].split(b"\0") if v.startswith(b"fallback_check="))
    # the plain settings stay, the scripts make room for ours
    env = [v for v in bytes(code[at:end]).split(b"\0") if v and b"\n" not in v and b"run " not in v]
    env += [check.replace(b"env save", b"env set did saved"), b"""bootcmd=
for a in 1 2; do for n in -1 1 2; do for t in -1 0 1 2; do
env set active_image $a; env set new_image $n; env set boot_try $t; env set did kept
if run fallback_check; then echo "@$a $n $t: ${active_image} ${new_image} ${boot_try} ${did}"
else echo "@$a $n $t: stops"; fi
done; done; done; echo @end"""]
    env = b"\0".join(env) + b"\0\0"
    assert len(env) <= end - at
    code[at:at + len(env)] = env
    return bytes(code)


class Chip:
    """Registers: they keep what is written, and a few have to say more than 0."""

    def __init__(self):
        self.regs = {
            0x1FB00064: 0xB0000,                    # chip: EN7523
            0x1FB00284: (32 << 20) | (250 << 10),   # 32 * 16 MiB of RAM, 250 MHz bus
            0x1FA201C4: 0x500,                      # SPI clock divider
        }
        self.text = ""
        self.flip = 0

    def read(self, _uc, offset, _size, base):
        addr = base + offset
        if UART <= addr < UART + 0x30:
            return 0x60                             # line status: ready to send
        if 0x1FA10000 <= addr < 0x1FA12000:         # flash controller: never keep it waiting
            self.flip ^= 1
            return self.flip
        return self.regs.get(addr, 0)

    def write(self, _uc, offset, _size, value, base):
        addr = base + offset
        if addr == UART and value & 0xFF in (*range(32, 127), 10):
            self.text += chr(value & 0xFF)
        self.regs[addr] = value


def run(code, image, done):
    """Run U-Boot until done(chip, address) says so, at one of the entry addresses."""
    uc = uni.Uc(uni.UC_ARCH_ARM, uni.UC_MODE_ARM)
    uc.ctl_set_cpu_model(arm.UC_CPU_ARM_CORTEX_A15)
    chip = Chip()
    uc.mem_map(RAM, RAM_SIZE)
    for base, size in ((0x1C000000, 0x4000000), (0x8000000, 0x2000000), (0x20000000, 0x10000000)):
        uc.mmio_map(base, size, chip.read, base, chip.write, base)
    uc.mem_write(BASE, code)
    uc.mem_write(IMAGE, image)
    done(uc, chip)
    uc.reg_write(arm.UC_ARM_REG_CPSR, 0x1D3)
    try:
        uc.emu_start(BASE, 0, timeout=SECONDS * 1000000)
    except uni.UcError as error:
        print("emulator:", error)
    return uc, chip.text


def flags(partition, volume):
    def done(uc, chip):
        def written(uc, _access, _addr, _size, _value, _data):
            if chip.text.endswith("@end"):
                uc.emu_stop()
        uc.hook_add(uni.UC_HOOK_MEM_WRITE, written, begin=UART, end=UART + 3)

    _, said = run(with_flags(partition, volume), b"", done)
    if "@end" not in said:
        sys.exit("FAIL  U-Boot did not get to the end:\n" + said[-600:])
    for line in said.splitlines():
        if line.startswith("@") and line != "@end":
            print(line[1:])


def start(partition, image, config, tree_out):
    # "Starting kernel" is followed by a jump to the entry address of the image
    entry = []

    def done(uc, chip):
        def started(uc, address, _size, _data):
            if "Starting kernel" in chip.text:
                entry.append(address)
                uc.emu_stop()

        for address in (0x80200000, 0x80208000, 0x80088000):
            uc.hook_add(uni.UC_HOOK_CODE, started, begin=address, end=address + 3)

    uc, said = run(with_image(partition, config), image, done)
    print(said[max(said.find("## Loading kernel"), 0):].strip())
    if not entry:
        sys.exit("FAIL  U-Boot does not start this image.")
    tree = uc.reg_read(arm.UC_ARM_REG_R2)
    magic, size = struct.unpack(">II", uc.mem_read(tree, 8))
    if magic != 0xD00DFEED:
        sys.exit("FAIL  U-Boot passes no device tree.")
    if tree_out:
        with open(tree_out, "wb") as out:
            out.write(uc.mem_read(tree, size))
    print(f"ok    U-Boot starts this image at {entry[0]:#x}")


def main():
    args = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    args.add_argument("--config", default="en7523-sutlej-mt41p")
    args.add_argument("--flags", action="store_true")
    args.add_argument("partition")
    args.add_argument("image")
    args.add_argument("tree_out", nargs="?")
    args = args.parse_args()
    partition, image = (open(name, "rb").read() for name in (args.partition, args.image))
    if args.flags:
        flags(partition, image)
    else:
        start(partition, image, args.config, args.tree_out)


if __name__ == "__main__":
    main()
