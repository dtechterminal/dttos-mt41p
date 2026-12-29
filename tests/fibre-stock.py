#!/usr/bin/env python3
"""What the stock phy.ko writes to set the fibre receiver up for GPON.

Runs the stock module in an emulator (unicorn) and prints every register write
and delay between the PHY reset and "ready", for three start values of the
registers. The parent's test_en7523.c compares our driver with that list
(packages/g2425g-gpon/tests/expected/en7523-phy.trace). This checks that the
list there is still what stock does, or makes it anew:

    tests/fibre-stock.py                    compare
    tests/fibre-stock.py --print > FILE     make

Needs python-unicorn, python-pyelftools and the flash backup, which is not in
git: skipped without them. MT41P_PHY_KO and MT41P_PARENT name other places.
"""
import glob
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
TOP = os.path.dirname(HERE)
PARENT = os.environ.get('MT41P_PARENT', TOP + '/parent')
WANT = PARENT + '/packages/g2425g-gpon/tests/expected/en7523-phy.trace'
KO = os.environ.get('MT41P_PHY_KO') or next(iter(sorted(glob.glob(
    TOP + '/backups/flash-*/unpacked/rootfs2/lib/modules/*/phy.ko'))), '')

SCU, CHIP_SCU = 0x1fb00000, 0x1fa20000
TX_OFF_LED = 42             # stock's name for GPIO 16: "on" is laser off
CODE, STUBS, HEAP, STACK = 0x10000000, 0x11000000, 0x12000000, 0x13000000

# the kernel's helpers around single registers (read from the stock kernel)
HELPERS = {'SCU_RST_RG': SCU + 0x830, 'WAN_CONF': SCU + 0x70, 'GPIO_SSR': SCU + 0x860,
           'SCU_RST_ACC_CHK_BMA': SCU + 0x92c, 'IOMUX_CTRL_3': CHIP_SCU + 0x218}


def start_value(state, addr):
    """The same as start_value() in test_en7523.c."""
    v = (0, 0xffffffff, (addr * 0x9e3779b1 ^ addr >> 3) & 0xffffffff)[state]
    if addr == CHIP_SCU + 0x254:
        v |= 1 << 19        # 25 MHz crystal
    if v == 0xffffffff and addr in (SCU + 0x860, SCU + 0x92c):
        v >>= 1             # all ones there is a failed read
    return v


def flt(x):
    return struct.unpack('<f', struct.pack('<I', x & 0xffffffff))[0]


def unflt(x):
    return struct.unpack('<I', struct.pack('<f', x))[0]


class Stock:
    def __init__(self, state):
        import unicorn as uc
        from unicorn import arm_const as arm
        self.arm = arm
        self.state, self.regs, self.log = state, {}, []
        self.chip = {0x170: 3, 0x171: 0, 0x15c: 7}      # an EN7571 answers
        self.stubs, self.sym, self.heap = [], {}, HEAP
        self.u = u = uc.Uc(uc.UC_ARCH_ARM, uc.UC_MODE_ARM)
        u.ctl_set_cpu_model(arm.UC_CPU_ARM_CORTEX_A15)
        for base in (CODE, STUBS, HEAP, STACK):
            u.mem_map(base, 0x200000)
        u.mem_write(STUBS, bytes.fromhex('1eff2fe1') * 0x400)       # bx lr
        u.hook_add(uc.UC_HOOK_CODE, self.stub, begin=STUBS, end=STUBS + 0xfff)
        self.load()

    # memory and calls
    def r32(self, a):
        return struct.unpack('<I', self.u.mem_read(a, 4))[0]

    def w32(self, a, v):
        self.u.mem_write(a, struct.pack('<I', v & 0xffffffff))

    def arg(self, i):
        if i < 4:
            return self.u.reg_read(self.arm.UC_ARM_REG_R0 + i)
        return self.r32(self.u.reg_read(self.arm.UC_ARM_REG_SP) + 4 * (i - 4))

    def alloc(self, n):
        a = self.heap
        self.heap += (n + 63) & ~63
        return a

    def call(self, name, *args):
        end = STUBS + 0xffc
        for i in range(4):
            self.u.reg_write(self.arm.UC_ARM_REG_R0 + i, args[i] if i < len(args) else 0)
        self.u.reg_write(self.arm.UC_ARM_REG_SP, STACK + 0x100000)
        self.u.reg_write(self.arm.UC_ARM_REG_LR, end)
        self.u.emu_start(self.sym[name], end)

    # registers
    def read(self, a):
        a &= 0x1fffffff         # stock uses 0xbfaf... for 0x1faf...
        return self.regs.get(a, start_value(self.state, a))

    def write(self, a, v):
        a &= 0x1fffffff
        self.regs[a] = v
        self.log.append(('W', a, v))

    # what the module calls outside of itself
    def import_(self, name):
        a = self.arg
        if name[:4] in ('GET_', 'SET_') and name[4:] in HELPERS:
            reg = HELPERS[name[4:]]
            return self.read(reg) if name[0] == 'G' else self.write(reg, a(0))
        if name == 'get_pon_phy_data':
            return self.read(a(0))
        if name == 'set_pon_phy_data':
            return self.write(a(0), a(1))
        if name == 'GET_RGS_XTAL_FREQ':
            return self.read(CHIP_SCU + 0x254) >> 19 & 1
        if name == 'udelay':
            self.log.append(('D', round(a(0) / 214748)))
        elif name == 'msleep':
            self.log.append(('D', a(0) * 1000))
        elif name in ('ledTurnOn', 'ledTurnOff'):
            self.log.append((name, a(0)))
        elif name == 'SIF_X_Read':
            sub, buf, n = a(4), a(5), a(6) & 0xffff
            self.u.mem_write(buf, bytes(self.chip.get(sub + i, 0) for i in range(n)))
            return n
        elif name == 'SIF_X_Write':
            sub, buf, n = a(4), a(5), a(6) & 0xffff
            self.chip.update((sub + i, b) for i, b in enumerate(self.u.mem_read(buf, n)))
            return n
        elif name in ('__kmalloc', 'kthread_create_on_node', 'alloc_workqueue',
                      'proc_mkdir', 'create_proc_entry'):
            return self.alloc(a(0) if name == '__kmalloc' else 256)
        elif name in ('memset', 'memcpy'):
            if a(2):
                self.u.mem_write(a(0), bytes([a(1) & 255]) * a(2) if name == 'memset'
                                 else bytes(self.u.mem_read(a(1), a(2))))
            return a(0)
        elif name == 'filp_open':
            return -2
        elif name.startswith('__aeabi_'):
            return self.soft_float(name[8:])
        elif name == 'panic':
            raise SystemExit('stock calls panic()')
        return 0

    def soft_float(self, op):
        a, b = self.arg(0), self.arg(1)
        if op in ('fadd', 'fsub', 'fmul', 'fdiv'):
            x, y = flt(a), flt(b)
            return unflt({'fadd': x + y, 'fsub': x - y, 'fmul': x * y}[op]
                         if op != 'fdiv' else x / y if y else 0.0)
        if op.startswith('fcmp'):
            x, y = flt(a), flt(b)
            return int({'eq': x == y, 'ge': x >= y, 'gt': x > y, 'le': x <= y, 'lt': x < y}[op[4:]])
        if op in ('i2f', 'ui2f'):
            return unflt(float(a - (1 << 32) if op == 'i2f' and a >> 31 else a))
        if op in ('f2iz', 'f2uiz'):
            return int(flt(a))
        if op == 'uidiv':
            return a // b if b else 0
        return 0            # doubles: only in texts and measured values

    def stub(self, _uc, addr, _size, _data):
        name = self.stubs[(addr - STUBS) // 4] if (addr - STUBS) // 4 < len(self.stubs) else None
        if name:
            r = self.import_(name)
            self.u.reg_write(self.arm.UC_ARM_REG_R0, (r or 0) & 0xffffffff)

    def new_stub(self, name):
        self.stubs.append(name)
        return STUBS + 4 * (len(self.stubs) - 1)

    # the module
    def load(self):
        from elftools.elf.elffile import ELFFile
        with open(KO, 'rb') as fh:
            elf = ELFFile(fh)
            at, where = CODE, {}
            for i, sec in enumerate(elf.iter_sections()):
                if sec['sh_flags'] & 2 and sec['sh_size']:
                    at = (at + 63) & ~63
                    where[i] = at
                    if sec['sh_type'] != 'SHT_NOBITS':
                        self.u.mem_write(at, sec.data())
                    at += sec['sh_size']
            val = []
            for s in elf.get_section_by_name('.symtab').iter_symbols():
                shn = s['st_shndx']
                if shn == 'SHN_UNDEF' and s.name:
                    if s.name in ('arm_delay_ops', 'jiffies', '__stack_chk_guard'):
                        v = self.alloc(64)
                        if s.name == 'arm_delay_ops':
                            fn = self.new_stub('udelay')
                            for k in range(3):
                                self.w32(v + 4 * k, fn)
                    else:
                        v = self.new_stub(s.name)
                else:
                    v = where.get(shn, 0) + s['st_value'] if isinstance(shn, int) else 0
                    if shn in where and s['st_info']['type'] in ('STT_FUNC', 'STT_OBJECT'):
                        self.sym[s.name] = v
                val.append(v)
            for sec in elf.iter_sections():
                if sec['sh_type'] == 'SHT_REL' and sec['sh_info'] in where:
                    for r in sec.iter_relocations():
                        self.relocate(where[sec['sh_info']] + r['r_offset'],
                                      r['r_info_type'], val[r['r_info_sym']])

    def relocate(self, p, kind, s):
        w = self.r32(p)
        if kind == 2:                       # ABS32
            w += s
        elif kind in (28, 29):              # CALL, JUMP24
            off = (w & 0xffffff ^ 0x800000) - 0x800000
            w = w & 0xff000000 | (s + 4 * off - p) >> 2 & 0xffffff
        elif kind in (43, 44):              # MOVW, MOVT
            add = w >> 4 & 0xf000 | w & 0xfff
            v = s + ((add ^ 0x8000) - 0x8000) & 0xffffffff
            v = v >> 16 if kind == 44 else v & 0xffff
            w = w & 0xfff0f000 | (v & 0xf000) << 4 | v & 0xfff
        elif kind == 42:                    # PREL31, unwind tables
            w = s + w - p & 0x7fffffff | w & 0x80000000
        elif kind not in (0, 40):
            raise SystemExit('relocation type %d' % kind)
        self.w32(p, w)


def offsets():
    """Every PHY offset in the module's code: what get_ and set_pon_phy_data() get."""
    from elftools.elf.elffile import ELFFile
    found = set()
    with open(KO, 'rb') as fh:
        elf = ELFFile(fh)
        syms = elf.get_section_by_name('.symtab')
        for sec in elf.iter_sections():
            if sec['sh_type'] != 'SHT_REL' or not elf.get_section(sec['sh_info'])['sh_flags'] & 4:
                continue
            code = elf.get_section(sec['sh_info']).data()
            calls = {r['r_offset'] for r in sec.iter_relocations()
                     if syms.get_symbol(r['r_info_sym']).name in ('get_pon_phy_data', 'set_pon_phy_data')}
            const = {}
            for pc in range(0, len(code) - 3, 4):
                w = struct.unpack_from('<I', code, pc)[0]
                rd, imm = w >> 12 & 15, w >> 4 & 0xf000 | w & 0xfff
                if w >> 20 == 0xe30:                    # movw rd, #imm
                    const[rd] = imm
                elif w >> 20 == 0xe3a:                  # mov rd, #imm8 rotated
                    const[rd] = ((w & 255) << 32 | w & 255) >> 2 * (w >> 8 & 15) & 0xffffffff
                elif w >> 20 == 0xe34 and rd in const:  # movt rd, #imm
                    const[rd] = imm << 16 | const[rd] & 0xffff
                elif w & 0xfffffff0 == 0xe1a00000:      # mov r0, rm
                    const[0] = const.get(w & 15)
                a = const.get(0)
                if pc in calls:
                    if a and a & 0x1fff0000 == 0x1faf0000:
                        found.add(a & 0xffff)
                    const.pop(0, None)
    return sorted(found)


def trace():
    runs = []
    for state in range(3):
        e = Stock(state)
        e.call('pon_phy_init')              # finds the optics chip
        e.regs.clear()                      # as a reset would
        e.log.clear()
        # the MAC driver's calls when the fibre is started for GPON
        e.call('phy_mode_config_for_mac', 1, 0)
        e.call('phy_mode_config_for_mac', 1, 0)
        e.call('xpon_phy_start')
        if ('ledTurnOff', TX_OFF_LED) in e.log:
            raise SystemExit('stock lets the laser go while it sets the receiver up')
        runs.append([x for x in e.log if x[0] in 'WD'])
    if len({tuple((x[0], x[1]) for x in r) for r in runs}) != 1:
        raise SystemExit('the order of the writes depends on the register values')
    out = ['# Stock phy.ko of the GX Group MT41P: PHY reset to "ready", GPON.',
           '# O: the offsets in the PHY window that its code uses at all. After that',
           '# W address, value for each of three start states; D microseconds.',
           "# Made by the MT41P repository's tests/fibre-stock.py."]
    off = ['%04x' % x for x in offsets()]
    out += ['O ' + ' '.join(off[i:i + 14]) for i in range(0, len(off), 14)]
    for x in zip(*runs):
        if x[0][0] == 'D':
            out.append('D %d' % x[0][1])
        else:
            out.append('W %08x %s' % (x[0][1], ' '.join('%08x' % y[2] for y in x)))
    return '\n'.join(out) + '\n'


def main():
    if not os.path.isfile(KO):
        print('stock phy.ko: SKIPPED (no backup here)')
        return 0
    try:
        import elftools         # noqa: F401
        import unicorn          # noqa: F401
    except ImportError as e:
        print('stock phy.ko: SKIPPED (%s)' % e)
        return 0
    text = trace()
    if '--print' in sys.argv[1:]:
        sys.stdout.write(text)
        return 0
    if not os.path.isfile(WANT):
        print('stock phy.ko: SKIPPED (%s is not there)' % WANT)
        return 0
    with open(WANT) as fh:
        if fh.read() != text:
            print("FAIL stock phy.ko: the parent's list is not what stock does")
            return 1
    print("stock phy.ko: the parent's list is what stock does (%d writes)" % text.count('\nW'))
    return 0


if __name__ == '__main__':
    sys.exit(main())
