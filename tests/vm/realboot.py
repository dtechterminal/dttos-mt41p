"""The router's real U-Boot, whole and unchanged, on the made-up flash chip of the
virtual router: it attaches the UBI by itself, reads its environment, picks the bank,
saves the flags, reads boot<N> and jumps to the kernel. The chip is the memory file
of vm.py: what U-Boot writes is there afterwards. Needs python-unicorn.

  realboot.py <copy of the U-Boot partition> <memory file> [<cut: lose the power at this
      write, 0 for not at all> [<fault>]]
<fault> is <kind>:<block>:<page>:<count>: this page is read wrong that often, and what is
in the flash is all right. Kind 1: it reads as empty. Kind 2: nonsense, and the chip says
that it has an error.
Prints one line of JSON, with everything U-Boot says in it."""
import importlib.util, json, mmap, pathlib, re, sys
import unicorn as uni
from unicorn import arm_const as arm

spec = importlib.util.spec_from_file_location("ubootstart", pathlib.Path(__file__).resolve().parent.parent / "uboot-start.py")
u = importlib.util.module_from_spec(spec)
spec.loader.exec_module(u)
FLASH, SIZE, BLOCK, PAGE = 512 << 20, 512 << 20, 0x20000, 2048
STATE, BLOCKS = FLASH + SIZE, FLASH + SIZE + SIZE // PAGE
NOT = bytes(255 - i for i in range(256))
READ, WRITE = 0x9EF9026C, 0x9EF901E0        # en75xx_spi's two transfer functions, after relocation


class Cut(Exception):
    pass


class Nand:
    """an EM73E044VCE on SPI"""

    def __init__(self, path, cut=0, fault=""):
        self.f = open(path, "r+b")
        self.m = mmap.mmap(self.f.fileno(), 0)
        self.reg = {0xA0: 0x38, 0xB0: 0x10, 0xC0: 0}
        self.cache = bytearray(b"\xff" * (PAGE + 128))
        self.cmd = bytearray()
        self.out = b""
        self.wren = False
        self.ops, self.cut, self.erased, self.programmed, self.notes, self.off = 0, cut, [], [], [], False
        self.reads = self.hits = 0
        self.fault = [int(x) for x in fault.split(":")] if fault else [0] * 4

    def wrong(self, page):
        kind, block, at, count = self.fault
        if not count or page != block * 64 + at:
            return 0
        self.fault[3] -= 1
        self.hits += 1
        return kind

    def bad(self, block):
        return block in (1000, 2000, 3000) or self.m[BLOCKS + block] == 2

    def select(self):
        self.cmd = bytearray()

    def data_in(self, data):
        self.cmd += data

    def data_out(self, n):
        c = self.cmd
        op = c[0]
        if op == 0x9F:
            return (b"\xd5\x3b" * n)[:n]
        if op == 0x0F:
            return bytes([self.reg.get(c[1], 0)] * n)
        if op in (0x03, 0x0B, 0x3B, 0x6B, 0xBB, 0xEB):
            col = ((c[1] << 8) | c[2]) & 0xFFF
            return bytes(self.cache[col:col + n]).ljust(n, b"\xff")
        self.notes.append(f"read after {c[:4].hex()}")
        return b"\xff" * n

    def deselect(self):
        c = self.cmd
        if not c or self.off:
            return
        op = c[0]
        if op == 0x1F:
            self.reg[c[1]] = c[2]
        elif op == 0x06:
            self.wren = True
        elif op == 0x04:
            self.wren = False
        elif op == 0x13:
            page = int.from_bytes(c[1:4], "big")
            self.reads += 1
            at = FLASH + page * PAGE
            self.cache[:PAGE] = self.m[at:at + PAGE].translate(NOT)
            self.cache[PAGE:] = b"\xff" * 128
            wrong = self.wrong(page)
            if wrong:
                self.cache[:PAGE] = (b"\xff" if wrong == 1 else b"\x5a") * PAGE
            if self.bad(page // 64):
                self.cache[PAGE:PAGE + 2] = b"\0\0"
            self.reg[0xC0] = 0x20 if self.m[STATE + page] == 2 or wrong == 2 else 0
        elif op in (0x02, 0x32, 0x84, 0x34, 0xA2, 0x44):
            col = ((c[1] << 8) | c[2]) & 0xFFF
            if op in (0x02, 0x32, 0xA2):
                self.cache[:] = b"\xff" * len(self.cache)
            data = c[3:]
            self.cache[col:col + len(data)] = data
            del self.cache[PAGE + 128:]
        elif op == 0x10:
            page = int.from_bytes(c[1:4], "big")
            self.step(page, None)
        elif op == 0xD8:
            page = int.from_bytes(c[1:4], "big")
            self.step(page, page // 64)
        elif op not in (0x9F, 0x0F, 0xFF, 0x03, 0x0B, 0x3B, 0x6B, 0xBB, 0xEB):
            self.notes.append(f"unknown command {c[:4].hex()}")

    def step(self, page, erase):
        if not self.wren or self.reg[0xA0] & 0x38:
            self.notes.append("a write while it is locked")
            self.reg[0xC0] = 0x08
            return
        self.wren = False
        self.reg[0xC0] = 0
        if page < 512:
            self.notes.append(f"WRITES INTO U-BOOT'S OWN PARTITION, page {page}")
        self.ops += 1
        cut = self.cut and self.ops == self.cut
        if erase is not None:
            self.erased.append(erase)
            n = 32 if cut else 64
            self.m[FLASH + erase * BLOCK:FLASH + erase * BLOCK + n * PAGE] = bytes(n * PAGE)
            self.m[STATE + erase * 64:STATE + erase * 64 + 64] = bytes(n) + b"\2" * (64 - n)
        else:
            self.programmed.append(page)
            if self.cache[PAGE:PAGE + 2] == b"\0\0":
                self.notes.append(f"marks block {page // 64} bad")
                self.m[BLOCKS + page // 64] = 2
                return
            if self.m[STATE + page]:
                self.notes.append(f"page {page} written twice")
                self.reg[0xC0] = 0x08
                return
            n = PAGE // 2 if cut else PAGE
            self.m[FLASH + page * PAGE:FLASH + page * PAGE + n] = bytes(self.cache[:n]).translate(NOT)
            self.m[STATE + page] = 2 if cut else 1
        if cut:
            self.off = True


class Result:
    pass


def start(uboot, path, cut=0, fault="", seconds=240):
    code = bytes(u.unpack(pathlib.Path(uboot).read_bytes())[0])
    uc = uni.Uc(uni.UC_ARCH_ARM, uni.UC_MODE_ARM)
    uc.ctl_set_cpu_model(arm.UC_CPU_ARM_CORTEX_A15)
    chip, nand = u.Chip(), Nand(path, cut, fault)
    lr, pc, r0, r1, r2 = arm.UC_ARM_REG_LR, arm.UC_ARM_REG_PC, arm.UC_ARM_REG_R0, arm.UC_ARM_REG_R1, arm.UC_ARM_REG_R2
    res = Result()
    res.entry = None

    def rd(uc_, off, size, base):
        a = base + off
        if 0x1FA10000 <= a < 0x1FA10140:
            return {0x24: 1}.get(a & 0xFFF, 0)
        if 0x1FA11000 <= a < 0x1FA12000:
            return chip.regs.get(a, 0)
        return chip.read(uc_, off, size, base)

    def wr(uc_, off, size, value, base):
        a = base + off
        if 0x1FA10000 <= a < 0x1FA10140:
            if a & 0xFFF == 0x28:
                op, n = value >> 9, value & 0x1FF
                if op == 1:
                    nand.select()
                elif op == 0:
                    nand.deselect()
                    if nand.off:
                        uc_.emu_stop()
            return
        chip.write(uc_, off, size, value, base)
        # the SPI to NFI bridge: DMA between memory and the chip's cache
        if a == 0x1FA11008 and value & 0x300:
            regs = chip.regs
            if value & 0x100:
                n = regs.get(0x1FA1153C, 0) & 0x1FFF
                col = regs.get(0x1FA11514, 0) & 0xFFF
                nand.select(); nand.data_in(bytes([regs.get(0x1FA11510, 3) & 0xFF, col >> 8, col & 0xFF, 0]))
                uc_.mem_write(regs[0x1FA11080], nand.data_out(n))
                nand.deselect()
                regs[0x1FA11550] = 1 << 25
            else:
                n = regs.get(0x1FA1153C, 0) >> 16 & 0x1FFF
                col = regs.get(0x1FA11528, 0) & 0xFFF
                nand.select(); nand.data_in(bytes([regs.get(0x1FA11524, 0x200) >> 8 & 0xFF, col >> 8, col & 0xFF]) + bytes(uc_.mem_read(regs[0x1FA11080], n)))
                nand.deselect()
                regs[0x1FA11550] = 1 << 26
            regs[0x1FA11014] = 0x40
        if a == u.UART and value & 0xFF == 10 and re.search(r"stopping boot|resetting \.\.\.|=> ", chip.text[-60:]):
            res.ended = True
            uc_.emu_stop()

    def transfer(uc_, address, _size, _data):
        buf, n = uc_.reg_read(r1), uc_.reg_read(r2)
        if address == READ:
            uc_.mem_write(buf, nand.data_out(n))
        else:
            nand.data_in(uc_.mem_read(buf, n))
        uc_.reg_write(r0, 0)
        uc_.reg_write(pc, uc_.reg_read(lr))

    def started(uc_, address, _size, _data):
        if "Starting kernel" in chip.text:
            res.entry = address
            uc_.emu_stop()

    uc.mem_map(u.RAM, u.RAM_SIZE)
    for base, size in ((0x1C000000, 0x4000000), (0x8000000, 0x2000000), (0x20000000, 0x10000000)):
        uc.mmio_map(base, size, rd, base, wr, base)
    uc.mem_write(u.BASE, code)
    for at in READ, WRITE:
        uc.hook_add(uni.UC_HOOK_CODE, transfer, begin=at, end=at + 3)
    for at in 0x80200000, 0x80208000, 0x80088000:
        uc.hook_add(uni.UC_HOOK_CODE, started, begin=at, end=at + 3)
    uc.reg_write(arm.UC_ARM_REG_CPSR, 0x1D3)
    res.error = None
    try:
        uc.emu_start(u.BASE, 0, timeout=seconds * 1000000)
    except uni.UcError as e:
        res.error = str(e)
    nand.m.flush()
    res.text, res.notes, res.ops, res.reads = chip.text, nand.notes, nand.ops, nand.reads
    res.erased, res.programmed, res.cut, res.hits = nand.erased, nand.programmed, nand.off, nand.hits
    bank = re.findall(r"volume boot(\d) to 0*81800000", chip.text)
    res.bank = bank[-1] if bank and res.entry else ("cut" if nand.off else "refused " + bank[-1] if bank else "none")
    if res.entry:
        tree = uc.reg_read(r2)
        size = int.from_bytes(uc.mem_read(tree + 4, 4), "big")
        dtb = bytes(uc.mem_read(tree, size))
        m = re.search(rb"[ -~]*root=/dev/ubiblock0_(\d)[ -~]*", dtb)
        res.root = m[1].decode() if m else None
    nand.m.close()
    nand.f.close()
    return res


if __name__ == "__main__":
    r = start(sys.argv[1], sys.argv[2], int(sys.argv[3]) if len(sys.argv) > 3 else 0, *sys.argv[4:5])
    print(json.dumps({"bank": r.bank, "root": getattr(r, "root", None), "notes": r.notes, "ops": r.ops, "erased": r.erased,
                      "reads": r.reads, "error": r.error, "text": r.text, "cut": r.cut, "hits": r.hits}))
