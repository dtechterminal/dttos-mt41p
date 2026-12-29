#!/usr/bin/env python3
"""The CPU temperature and the random generator: our drivers against stock's code.

    tests/soc-stock.py [<built kernel tree>]

Runs the machine code of the stock firmware (boot loader BL2, kernel, thermal.ko)
and of our three compiled drivers in an emulator, with made-up register values,
and compares what they write and what temperature they come to.

It shows that we do the same as stock. Whether that is right on the chip, only
the router can say.

Needs python-unicorn, python-pyelftools, fdtget and the flash backup, which is
not in git: skipped without them. MT41P_BACKUP names another place for it.
"""
import glob
import hashlib
import io
import lzma
import os
import re
import struct
import subprocess
import sys

TOP = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BACKUP = os.environ.get('MT41P_BACKUP') or next(iter(sorted(glob.glob(TOP + '/backups/flash-*'))), '')
TREE = sys.argv[1] if len(sys.argv) > 1 else next(iter(sorted(glob.glob(
    TOP + '/openwrt/build_dir/target-*/linux-airoha_en7523/linux-6*'))), '')

try:
    import unicorn as uc
    from unicorn import arm_const as arm
    from elftools.elf.elffile import ELFFile
    assert os.path.exists(BACKUP + '/mtd0-uboot.bin')
except (ImportError, AssertionError):
    print('skipped: no unicorn, no pyelftools or no flash backup')
    sys.exit(0)

CHIP_SCU, SCU, PTP, TRNG = 0x1fa20000, 0x1fb00000, 0x1efbd000, 0x1faa1000
SPARE0 = PTP + 0xf20            # where BL2 puts the calibration
KERNEL, CODE, STUBS, HEAP, STACK = 0xc0088000, 0xd0000000, 0xd0400000, 0xd0800000, 0xd0c00000

# the one stock kernel these addresses are for
STOCK_SHA = '739c64db70927f23bfca5c2fe20ec17cc714e55391d14a649971e0eb6d2bc6a3'
STOCK = {
    'arm_heavy_mb': 0xc010e1ec, 'printk': 0xc01747f0, '__aeabi_idiv': 0xc0782020,
    '__aeabi_uidiv': 0xc0781ee0, '__aeabi_idivmod': 0xc07821bc, 'GET_HIR': 0xc01176a4,
    'hw_init_trng_module': 0xc011c310, 'trng_hw_init': 0xc011c3c0,
    'ecnt_trng_get_data': 0xc011c17c, 'trng_interrupt_handler': 0xc011c318,
    'thermal_init': 0xc011de38, 'thermal_TADC_mode': 0xc011de8c,
    'get_thermal_ADC': 0xc011deac, 'set_BG_CKEN': 0xc011e084,
    'get_ptp_dummy': 0xc011e0a0, 'set_ptp_high': 0xc011e0bc, 'set_ptp_low': 0xc011e104,
    'set_ptp_dis': 0xc011e12c, 'get_ptp_pdid': 0xc011e154, 'ptp_init': 0xc011e4d8,
}
# its pointers to the register blocks, and its table of delay functions
SCU_PRIV, TRNG_PRIV, PTP_PRIV, DELAY_OPS = 0xc0b3db60, 0xc0b3ddbc, 0xc0b3de04, 0xc092d814
TRNG_TYPE = 0xc0b11440          # one byte: 'M' for another generator, which has no raw data

BAD = 0


def check(what, good, more=''):
    global BAD
    print(('ok    ' if good else 'BAD   ') + what + ('' if good else ': ' + str(more)))
    BAD |= not good


class Machine:
    """Memory, registers and calls. Unknown functions return 0."""

    def __init__(self, regs):
        self.regs, self.writes, self.delays, self.seen = dict(regs), [], [], set()
        self.stubs, self.sym, self.do, self.heap = [], {}, {}, HEAP
        self.u = u = uc.Uc(uc.UC_ARCH_ARM, uc.UC_MODE_ARM)
        u.ctl_set_cpu_model(arm.UC_CPU_ARM_CORTEX_A15)
        for base in (CODE, STUBS, HEAP, STACK):
            u.mem_map(base, 0x400000)
        u.mem_write(STUBS, bytes.fromhex('1eff2fe1') * 0x400)
        u.mmio_map(0x1e000000, 0x2000000, lambda _u, o, n, _d: self.read(0x1e000000 + o), None,
                   lambda _u, o, n, v, _d: self.write(0x1e000000 + o, v), None)
        u.hook_add(uc.UC_HOOK_CODE, self.stub, begin=STUBS, end=STUBS + 0xfff)

    def read(self, a):
        self.seen.add(a)
        return self.regs.get(a, 0)

    def write(self, a, v):
        self.seen.add(a)
        self.regs[a] = v & 0xffffffff
        self.writes.append((a, v & 0xffffffff))

    def r32(self, a):
        return struct.unpack('<I', self.u.mem_read(a, 4))[0]

    def w32(self, a, v):
        self.u.mem_write(a, struct.pack('<I', v & 0xffffffff))

    def arg(self, i):
        if i < 4:
            return self.u.reg_read(arm.UC_ARM_REG_R0 + i)
        return self.r32(self.u.reg_read(arm.UC_ARM_REG_SP) + 4 * (i - 4))

    def alloc(self, n):
        a, self.heap = self.heap, self.heap + ((n + 63) & ~63)
        return a

    def stub_for(self, name):
        if name not in self.stubs:
            self.stubs.append(name)
        return STUBS + 4 * self.stubs.index(name)

    def stub(self, u, addr, _size, _data):
        i = (addr - STUBS) // 4
        if i < len(self.stubs):
            u.reg_write(arm.UC_ARM_REG_R0, (self.do.get(self.stubs[i], lambda: 0)() or 0) & 0xffffffff)
            u.reg_write(arm.UC_ARM_REG_R1, 0)

    def call(self, f, *args):
        end = STUBS + 0xffc
        for i in range(4):
            self.u.reg_write(arm.UC_ARM_REG_R0 + i, args[i] if i < len(args) else 0)
        self.u.reg_write(arm.UC_ARM_REG_SP, STACK + 0x200000)
        self.u.reg_write(arm.UC_ARM_REG_LR, end)
        self.u.emu_start(self.sym[f] if isinstance(f, str) else f, end)
        v = self.u.reg_read(arm.UC_ARM_REG_R0)
        return v - (1 << 32) if v >> 31 else v

    def load(self, path):
        """Link one ARM object file or module."""
        f, at, pos = ELFFile(io.BytesIO(open(path, 'rb').read())), {}, CODE
        for i, s in enumerate(f.iter_sections()):
            if s['sh_flags'] & 2 and s['sh_size']:
                pos = at[i] = (pos + 63) & ~63
                if s['sh_type'] != 'SHT_NOBITS':
                    self.u.mem_write(pos, s.data())
                pos += s['sh_size']
        value = []
        for y in f.get_section_by_name('.symtab').iter_symbols():
            sh = y['st_shndx']
            if sh == 'SHN_UNDEF':
                v = self.sym.get(y.name) or (self.stub_for(y.name) if y.name else 0)
            else:
                v = at.get(sh, 0) + y['st_value']
                if sh in at and y['st_info']['type'] in ('STT_FUNC', 'STT_OBJECT'):
                    self.sym[y.name] = v
            value.append(v)
        for s in f.iter_sections():
            if s['sh_type'] != 'SHT_REL' or s['sh_info'] not in at:
                continue
            for r in s.iter_relocations():
                p, v, t = at[s['sh_info']] + r['r_offset'], value[r['r_info_sym']], r['r_info_type']
                w = self.r32(p)
                if t == 2:                              # ABS32
                    w += v
                elif t in (28, 29):                     # CALL, JUMP24
                    d = ((w & 0xffffff ^ 0x800000) - 0x800000 << 2) + v - p
                    if not -1 << 25 <= d < 1 << 25:     # too far: over a jump
                        hop = self.alloc(8)
                        self.u.mem_write(hop, bytes.fromhex('04f01fe5') + struct.pack('<I', v))
                        d = hop - 8 - p
                    w = w & 0xff000000 | d >> 2 & 0xffffff
                elif t in (43, 44):                     # MOVW, MOVT
                    v += ((w >> 4 & 0xf000 | w & 0xfff) ^ 0x8000) - 0x8000
                    v = v >> 16 if t == 44 else v
                    w = w & 0xfff0f000 | (v & 0xf000) << 4 | v & 0xfff
                elif t == 42:                           # PREL31
                    w = w + v - p & 0x7fffffff | w & 0x80000000
                self.w32(p, w)

    def scu_writes(self):
        return [(a - CHIP_SCU, v) for a, v in self.writes if CHIP_SCU <= a < CHIP_SCU + 0x400]


def stock_image():
    fit, conf = BACKUP + '/ubi0_3-boot2.bin', '/configurations/en7523-sutlej-mt41p'
    get = lambda *a: subprocess.run(['fdtget', *a], stdout=subprocess.PIPE, check=True).stdout
    kernel = get(fit, conf, 'kernel').decode().strip()
    data = get('-t', 'r', fit, '/images/' + kernel, 'data')[:-1]
    return lzma.LZMADecompressor(format=lzma.FORMAT_ALONE).decompress(data)


def stock(regs):
    m = Machine(regs)
    m.u.mem_map(0xc0000000, 0x1000000)
    m.u.mem_write(KERNEL, IMAGE)
    m.sym.update(STOCK)
    for name in ('printk', 'arm_heavy_mb'):
        m.u.mem_write(STOCK[name], bytes.fromhex('04f01fe5') + struct.pack('<I', m.stub_for(name)))
    m.w32(DELAY_OPS + 4, m.stub_for('delay'))
    m.do['delay'] = lambda: m.delays.append(round(m.arg(0) / 214748))
    for where, blocks in ((SCU_PRIV, (0, SCU, CHIP_SCU)), (TRNG_PRIV, (0, TRNG)), (PTP_PRIV, (0, PTP))):
        p = m.alloc(64)
        for i, v in enumerate(blocks):
            m.w32(p + 4 * i, v)
        m.w32(where, p)
    return m


def ours(regs, path):
    m = Machine(regs)
    m.do.update({
        'devm_kmalloc': lambda: m.alloc(m.arg(1)),
        'devm_platform_ioremap_resource': lambda: m.base,
        'devm_kzalloc': lambda: m.alloc(m.arg(1)),
        'device_get_match_data': lambda: m.match,
        'syscon_regmap_lookup_by_phandle': lambda: 1,
        'of_iomap': lambda: (CHIP_SCU, SCU)[m.arg(1)],
        'platform_get_irq': lambda: 35,
        'usleep_range_state': lambda: m.delays.append(m.arg(0)),
        'jiffies_to_usecs': lambda: m.arg(0) * 10000,       # HZ=100
        'regmap_read': lambda: m.w32(m.arg(2), m.read(CHIP_SCU + m.arg(1))),
        'regmap_write': lambda: m.write(CHIP_SCU + m.arg(1), m.arg(2)),
        'regmap_update_bits_base': lambda: m.write(CHIP_SCU + m.arg(1), m.read(
            CHIP_SCU + m.arg(1)) & ~m.arg(2) | m.arg(3) & m.arg(2)),
        # a struct reg_field: register, lowest and highest bit
        'devm_regmap_field_alloc': lambda: m.fields.append((m.arg(2), m.arg(3), m.arg(4))) or len(m.fields),
        'regmap_field_read': lambda: m.w32(m.arg(1), field(*m.fields[m.arg(0) - 1])),
        'devm_thermal_of_zone_register': lambda: m.zones.append(m.arg(2)) or 1,
        'thermal_zone_device_priv': lambda: m.zones[0],
        'devm_hwrng_register': lambda: setattr(m, 'rng', m.arg(1)),
    })
    field = lambda reg, lo, hi: m.read(CHIP_SCU + reg) >> lo & (1 << hi - lo + 1) - 1
    m.fields, m.zones = [], []
    # the divisions are the compiler's own code, take stock's
    m.u.mem_map(0xc0000000, 0x1000000)
    m.u.mem_write(KERNEL, IMAGE)
    m.sym.update((n, STOCK[n]) for n in ('__aeabi_idiv', '__aeabi_uidiv'))
    m.load(path)
    return m


def bl2_calibration(fuses):
    """BL2's function that copies fuses into registers, with these fuse bytes."""
    m = Machine({})
    code = open(BACKUP + '/mtd0-uboot.bin', 'rb').read(0x20000)
    m.u.mem_write(CODE, code)
    m.u.mem_map(0x08010000, 0x10000)            # a table for the USB PHY, not looked at

    def skip(u, addr, _size, _data):            # clear memory, other fuses, read a fuse byte
        off = addr - CODE
        if off == 0x14570:
            u.mem_write(m.arg(0), bytes(m.arg(2)))
        elif off == 0x3a10:
            u.reg_write(arm.UC_ARM_REG_R0, fuses[m.arg(0)])
        elif off != 0x14e40:
            return
        u.reg_write(arm.UC_ARM_REG_PC, u.reg_read(arm.UC_ARM_REG_LR))

    m.u.hook_add(uc.UC_HOOK_CODE, skip, begin=CODE + 0x3000, end=CODE + 0x15000)
    m.call(CODE + 0x3d88 + 5)                   # Thumb; behind a stray word
    return m


IMAGE = stock_image()
if hashlib.sha256(IMAGE).hexdigest() != STOCK_SHA:
    sys.exit('another stock kernel: the addresses in this test do not fit')
MODULES = sorted(glob.glob(BACKUP + '/unpacked/rootfs2/lib/modules/*/thermal.ko'))
FILES = {n: '%s/%s' % (TREE, n) for n in ('drivers/thermal/airoha_thermal.ko',
         'drivers/char/hw_random/airoha-trng.ko', 'drivers/clk/clk-en7523.o')}
for f in [*MODULES, *FILES.values()]:
    if not os.path.exists(f):
        sys.exit('missing: ' + f)

# --- calibration: which bits BL2 fills, and only when the fuses say so
fuses = bytearray((i * 73 + 29) & 255 for i in range(256))
fuses[0x6b // 8] &= ~(1 << 0x6b % 8)            # no USB values
word = lambda bit, n: int.from_bytes(fuses, 'little') >> bit & (1 << n) - 1
fuses[0x6a // 8] |= 1 << 0x6a % 8
m = bl2_calibration(fuses)
check('BL2 copies the calibration into bits 15:0 of PTPSPARE0',
      m.regs == {SPARE0: word(648, 16), SPARE0 + 4: word(1464, 32), SPARE0 + 8: word(1496, 8)},
      {hex(a): hex(v) for a, v in m.regs.items()})
fuses[0x6a // 8] &= ~(1 << 0x6a % 8)
check('BL2 copies nothing without the fuse that says it is there', not bl2_calibration(fuses).regs)

# --- temperature
for version in (2, 3):
    for spare in (0, 0x8123, 0x5a5a8400):       # no calibration, one, one with other bits above
        start = {SCU + 0x64: 12 << 16, SCU + 0x5c: 0xabcd0000 | version, SPARE0: spare,
                 CHIP_SCU + 0x2ec: 0x1203, CHIP_SCU + 0x29c: 0x40, CHIP_SCU + 0x2f0: 0x8800}
        s, o = stock(start), ours(start, FILES['drivers/thermal/airoha_thermal.ko'])
        s.load(MODULES[0])
        s.call('set_BG_CKEN')                   # the kernel, before the module is loaded
        s.call('init_module')
        high, low = (s.regs.get(PTP + r, 0) << 4 for r in (0x824, 0x82c))
        o.base, o.match = PTP, o.sym['en7523_data']
        ret = o.call('airoha_thermal_probe', o.alloc(4096))
        name = 'version %d, calibration %#x' % (version, spare)
        # stock leaves the protection open, we close it as we found it
        check(name + ': same writes to the chip SCU',
              ret == 0 and s.scu_writes() + [(0x264, 0)] == o.scu_writes(), (ret, s.scu_writes(), o.scu_writes()))
        check(name + ': nothing else written', len(o.writes) == len(o.scu_writes()), o.writes)
        limits = []
        for adc in (high, low):
            s.regs[CHIP_SCU + 0x2f0] = adc
            limits.append(s.call('ThermalGetT') / 10)
        check(name + ": stock's thresholds are 120 and 110 degrees, less than one step off",
              119 < limits[0] <= 120 and 109 < limits[1] <= 110, limits)
        out, wrong, shown = o.alloc(4), [], []
        for adc in (*range(0, 65536, 97), *range(0x7a00, 0x9400, 7), 0xffff):
            s.regs[CHIP_SCU + 0x2f0] = o.regs[CHIP_SCU + 0x2f0] = adc
            want = s.call('ThermalGetT') * 100
            ret = o.call('en7523_thermal_get_temp', 1, out)
            got = o.r32(out) - (o.r32(out) >> 31 << 32)
            if got != want or ret != (0 if -40000 <= want <= 150000 else -34):
                wrong.append((hex(adc), want, got, ret))
            elif not ret:
                shown.append(got)
        check(name + ': same temperature, %d values between %.1f and %.1f' % (
            len(shown), min(shown, default=0) / 1000, max(shown, default=0) / 1000),
            shown and not wrong, wrong[:4])
        for other in (0x71, 0xf1, 0xf2, 0x70):
            o.regs[CHIP_SCU + 0x2ec] = other
            if o.call('en7523_thermal_get_temp', 1, out) != -5:
                check(name + ': an error when the ADC measures something else', False, hex(other))

# --- random generator
HELD = 1 << 11 | 1 << 12                        # its two reset lines, in RESET
RESET = SCU + 0x830
READY = {TRNG + 0x800: 0x8001, TRNG + 0x824: 1 << 18 | 1 << 7, TRNG + 0x828: 0x12345678}

# which registers stock's functions use, and how long they wait
s = stock({**READY, TRNG + 0xc00: 1, TRNG + 0x838: 1 << 31})
s.call('trng_hw_init', 0, ord('A'))
s.call('trng_hw_init', 1, ord('A'))
word = s.alloc(4)
s.call('ecnt_trng_get_data', 0, word)
check('generator: stock takes the data from 0x828', s.r32(word) == 0x12345678, hex(s.r32(word)))
s.call('ecnt_trng_get_data', 1, word)
s.writes.clear()
s.call('trng_interrupt_handler')
pulse = [v for a, v in s.writes if a == RESET]
s.regs[TRNG + 0xc00] = 0                        # the other generator, at the start of the block
s.writes.clear()
other = s.seen.copy()
s.call('trng_interrupt_handler')
check("generator: stock's interrupt handler pulses bit 12 of 0x1fb00830, for the other generator bit 11",
      (pulse, [v for a, v in s.writes if a == RESET]) == ([1 << 12, 0], [1 << 11, 0]), (pulse, s.writes))
used = sorted(a - TRNG for a in other if TRNG <= a < TRNG + 0x1000)
check('generator: the registers stock uses, without 0x808 and 0x818',
      used == [0x800, 0x804, 0x81c, 0x824, 0x828, 0x838, 0x83c, 0xc00], [hex(a) for a in used])
for f, args in (('trng_hw_init', (0, ord('A'))), ('ecnt_trng_get_data', (0, word))):
    s = stock({})
    s.w32(TRNG_TYPE, ord('A'))
    s.call(f, *args)
    check('generator: stock waits 10 times 1 ms in ' + f, s.delays == [1000] * 10, s.delays)

# the reset lines our device tree names
c = ours({}, FILES['drivers/clk/clk-en7523.o'])
ids = dict(re.findall(r'#define\s+(EN7523_TRNG\w*_RST)\s+(\d+)',
                      open(TREE + '/include/dt-bindings/reset/airoha,en7523-reset.h').read()))
half = lambda a: struct.unpack('<H', c.u.mem_read(a, 2))[0]
lines = [half(c.sym['en7523_rst_map'] + 2 * int(i)) for i in ids.values()]
check('generator: EN7523_TRNG_RST and EN7523_TRNG_MSTART_RST are bits 11 and 12 of 0x1fb00830',
      len(ids) == 2 and lines == [11, 12] and half(c.sym['en7581_rst_ofs']) == 0x830, (ids, lines))

def generator(chip, regs):
    """Our driver, with what it needs of the kernel. early: accesses that came too soon."""
    o = ours(regs, FILES['drivers/char/hw_random/airoha-trng.ko'])
    o.base, o.match, o.irqs, o.waited, o.now = TRNG, o.sym[chip + '_data'], [], [], 0
    o.clock, o.early, o.errors = chip == 'en7581', [], []
    read, write = o.read, o.write

    def ready(a):
        if TRNG <= a < TRNG + 0x1000 and not (o.clock and not o.regs.get(RESET, 0) & HELD):
            o.early.append(hex(a))
    o.read = lambda a: ready(a) or read(a)
    o.write = lambda a, v: ready(a) or write(a, v)
    o.do.update({
        'devm_clk_get_optional_enabled': lambda: setattr(o, 'clock', True),
        # EN7581: no resets in its device tree, so there is nothing to get
        'devm_reset_control_array_get': lambda: chip == 'en7523',
        'reset_control_deassert': lambda: o.arg(0) and o.write(RESET, o.regs.get(RESET, 0) & ~HELD),
        'devm_request_threaded_irq': lambda: o.irqs.append(1),
        'wait_for_completion_timeout': lambda: o.waited.append(o.arg(1)) or o.regs[TRNG + 0x824] >> 18 & 1,
        'ktime_get': lambda: o.now,
        'usleep_range_state': lambda: setattr(o, 'now', o.now + o.arg(1) * 1000),
        '_dev_err': lambda: o.errors.append(1),
    })
    return o


MS = 10 ** 6
for start in (0, 2):                            # what bit 1 is after a reset is not known
    regs = {**READY, TRNG + 0x804: start, CHIP_SCU + 0x1e4: 0x00504000, CHIP_SCU + 0x1e8: 0x00060000}
    s = stock(regs)
    s.call('hw_init_trng_module')
    clock = s.scu_writes()
    s.call('trng_hw_init', 0, ord('A'))
    c = ours(regs, FILES['drivers/clk/clk-en7523.o'])
    gate = c.alloc(256)
    c.w32(gate, CHIP_SCU)
    device = c.alloc(4096)
    c.do['clk_hw_get_dev'] = lambda: device
    c.call('en7523_trng_enable', gate + 4)
    on = c.call('en7523_trng_is_enabled', gate + 4)
    check('generator: same clock bits as stock, no others', clock == c.scu_writes() and on == 1,
          (clock, c.scu_writes()))
    c.call('en7523_trng_disable', gate + 4)
    check('generator: switching the clock off leaves the rest alone',
          c.regs == {**regs, CHIP_SCU + 0x1ec: 0} and not c.call('en7523_trng_is_enabled', gate + 4), c.regs)
    for held in (0, HELD, 1 << 11, 1 << 12):
        for chip, done in (('en7523', 1), ('en7523', 0), ('en7581', 1), ('en7581', 0)):
            if chip == 'en7581' and held:
                continue
            # 0x400: another line in the register, must stay
            o = generator(chip, {**regs, RESET: 0x400 | held, **({} if done else {TRNG + 0x824: 0})})
            ret = o.call('airoha_trng_probe', o.alloc(4096)) or o.call('airoha_trng_init', o.rng)
            name = 'generator, resets %#x: ' % held
            if chip == 'en7581':                # as before, but 0.1 s in jiffies
                check('generator, EN7581: interrupt, 10 jiffies, resets not touched',
                      ret == (0 if done else -19) and o.irqs and o.waited == [10] and o.regs[RESET] == 0x400,
                      (ret, o.irqs, o.waited))
                continue
            check(name + 'clock on and resets released before the first access',
                  not o.early and o.regs[RESET] == 0x400 and TRNG + 0x818 in o.seen, (o.early, hex(o.regs[RESET])))
            if done:
                check(name + 'the control register ends as in stock',
                      ret == 0 and o.regs[TRNG + 0x804] == s.regs[TRNG + 0x804] == 0x80010002,
                      (ret, hex(o.regs[TRNG + 0x804])))
            else:
                check(name + 'no end of the health test means an error after 0.1 s, no interrupt used',
                      ret == -19 and 100 * MS <= o.now < 110 * MS and not o.irqs + o.waited,
                      (ret, o.now, o.irqs, o.waited))

for what, val in (('not ready', 0x8000), ('a counter that is not 0x80', 1)):
    o = generator('en7523', {**READY, TRNG + 0x800: val})
    ret = o.call('airoha_trng_probe', o.alloc(4096)) or o.call('airoha_trng_init', o.rng)
    check('generator: %s means an error after 10 ms' % what, ret == -19 and 10 * MS <= o.now < 11 * MS, (ret, o.now))

o = generator('en7523', READY)
ret = o.call('airoha_trng_probe', o.alloc(4096)) or o.call('airoha_trng_init', o.rng)
buf, got = o.alloc(4), []
for valid in (1, 0, 0, 0, 1, 0):
    o.regs[TRNG + 0x824], o.now = valid << 7, 0
    o.w32(buf, 0)
    got.append((o.call('airoha_trng_read', o.rng, buf, 4, 1), o.r32(buf), o.now // MS))
check('generator: data as in stock; without it an error after 10 ms, and one message, not one each time',
      ret == 0 and got == [(4, 0x12345678, 0) if v else (-110, 0, 10) for v in (1, 0, 0, 0, 1, 0)]
      and len(o.errors) == 1, (ret, got, o.errors))

sys.exit(BAD)
