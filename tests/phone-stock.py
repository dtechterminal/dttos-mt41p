#!/usr/bin/env python3
"""What the stock firmware writes to bring the phone chip up, against our driver.

Runs the stock modules pcm1.ko and spi.ko in an emulator (unicorn) up to the
point where the chip has said what it is, and records every register write. The
chip is played by class Chip below. Then it runs our own modules the same way,
with the settings of our device tree, and compares every register that both
write. Where we end up otherwise is in the list DIFFER, with the reason: any
other difference is an error, and so is one of these that is gone.

    tests/phone-stock.py                  stock against the list tests/phone-stock.trace
    tests/phone-stock.py --print > FILE   make that list
    tests/phone-stock.py --ours <dir>     the .ko files of tools/phone/build.sh, too

It fails when stock or our modules write a register that reaches GPIO 16, the
pin that holds the laser off, or the pin group of the fibre.

It says nothing about whether the real chip answers our driver.

Needs python-unicorn, python-pyelftools and the flash backup, which is not in
git: skipped without them. MT41P_STOCK_MODULES names another place for the
modules.
"""
import glob
import importlib.util
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
TOP = os.path.dirname(HERE)
LIST = HERE + '/phone-stock.trace'
MODULES = os.environ.get('MT41P_STOCK_MODULES') or next(iter(sorted(glob.glob(
    TOP + '/backups/flash-*/unpacked/rootfs2/lib/modules'))), '')

SCU, CHIP_SCU, PCM, WRAP, GPIO = 0x1fb00000, 0x1fa20000, 0x1fbd0000, 0x1fbd1000, 0x1fbf0200
# What stock's GET_HIR() gives, the upper half of 0x1fb00064. A guess: airoha_voip's
# documents say 12 for the EN7523, nobody has read it on this router.
EN7523 = 12
ZSI, ISI, CSI = 1, 2, 3                     # stock's names for the interfaces
# the answer of a PEF31001 with one line: the last byte is the part, bit 8 "one
# line". The rest is the chip's own number and date, here made up.
VERSION = bytes.fromhex('000001ac')
SLOTS = [PCM + r for r in (*range(4, 0x24, 4), *range(0x48, 0xa8, 4))]

spec = importlib.util.spec_from_file_location('fibre_stock', HERE + '/fibre-stock.py')
fibre = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fibre)


def pins_16(addr, old, new):
    """Why a write reaches GPIO 16 or the fibre's pins, or None."""
    if addr == CHIP_SCU + 0x214:            # pin groups: pcm2 is 16-19, pcm_spi 16-19 and 24-27
        for bit, name in ((13, 'pcm2'), (16, 'pcm_spi')):
            if new & ~old & 1 << bit:
                return 'pin group %s takes GPIO 16' % name
    if addr == CHIP_SCU + 0x218:
        return 'the register of the pin group pon'
    if addr == CHIP_SCU + 0x224:
        return 'the register that forces pins to be GPIOs'
    if GPIO <= addr < GPIO + 0x100:
        if addr in (GPIO, GPIO + 0x20):     # direction, two bits a pin: 0-15 and 16-31
            return 'direction of GPIO 16' if addr == GPIO + 0x20 and (old ^ new) & 3 else None
        if addr in (GPIO + 4, GPIO + 0x14):  # level and output enable
            return 'GPIO 16' if (old ^ new) >> 16 & 1 else None
        return 'a GPIO register nobody looked at: %#x' % addr
    return None


class Chip:
    """A PEF31001 behind the wrapper at 0x1fbd1000, as far as its identity.

    Every access starts with a write to CFG, then a header (0x7e write, 0xbe
    read) and a register. It answers in CSI mode only."""

    def __init__(self, log):
        self.log, self.frame, self.read, self.out, self.status = log, [], None, [], 0
        self.reset()

    def reset(self):
        self.mbox = [bytes(4)] * 3              # "I have started", three words of 32 bits

    def flush(self):
        f, self.frame = self.frame, []
        if self.read is not None and f:
            self.log.append(('chip', 'read  %02x, %d bytes' % (f[1], self.read)))
        elif f:
            self.log.append(('chip', 'write %02x %s' % (f[1], bytes(f[2:]).hex())))
            if f[1:] == [0x14, 0x86, 0, 0xe6, 0x0c]:    # the mailbox: "your version"
                self.mbox += [bytes(f[2:]), VERSION, bytes(4), bytes(4)]
        self.read = None

    def reg(self, a, v=None):
        """One access to the wrapper, a = offset. v None: read."""
        if v is None:
            if a == 8:
                return self.status
            if a == 12:
                return self.out.pop(0) if self.out else 0xff
            return 0
        if a == 0:
            self.flush()
        elif a == 4:
            self.frame.append(v & 255)
            self.status |= 2
        elif a == 8:
            # a written 1 clears "sent" and "received", bit 0 asks for a byte
            self.status &= ~(v & 6)
            if v & 1 and len(self.frame) >= 2 and not v & 6:
                if self.read is None:
                    self.read, self.out = 0, self.answer(self.frame[1])
                self.read += 1
                self.status |= 4
        return 0

    def answer(self, reg):
        # one byte that does not count, then the same again and again
        if reg == 0x18:                     # 16-bit words waiting, and the ROM is up
            return [0] + [2 * len(self.mbox), 0x10] * 4
        if reg == 0x10:                     # interrupts: something is waiting
            return [0] + [8 if self.mbox else 0, 0] * 4
        if reg == 0x14:
            return [0] + list(self.mbox.pop(0) if self.mbox else bytes(4)) * 2
        return []


class Machine(fibre.Stock):
    """fibre-stock.py's emulator for several modules at once, with the chip."""

    def __init__(self, state, modules, answers=True):
        self.modules, self.answers, self.mode, self.hir = modules, answers, None, EN7523
        super().__init__(state)
        self.chip = Chip(self.log)
        self.reach = []

    def load(self):
        from elftools.elf.elffile import ELFFile
        at, loaded, exported = fibre.CODE, [], {}
        for path in self.modules:
            with open(path, 'rb') as fh:
                elf, where, own = ELFFile(fh), {}, {}
                for i, sec in enumerate(elf.iter_sections()):
                    if sec['sh_flags'] & 2 and sec['sh_size']:
                        at = (at + 63) & ~63
                        where[i] = at
                        if sec['sh_type'] != 'SHT_NOBITS':
                            self.u.mem_write(at, sec.data())
                        at += sec['sh_size']
                syms = []
                for s in elf.get_section_by_name('.symtab').iter_symbols():
                    shn = s['st_shndx']
                    v = where.get(shn, 0) + s['st_value'] if isinstance(shn, int) else None
                    if shn in where and s.name:
                        own[s.name] = v
                        self.sym.setdefault(s.name, v)
                    syms.append((s.name, None if shn == 'SHN_UNDEF' else v or 0))
                for name, v in own.items():     # stock's modules do not name what they export
                    exported.setdefault(name, v)
                rel = [(where[sec['sh_info']] + r['r_offset'], r['r_info_type'], r['r_info_sym'])
                       for sec in elf.iter_sections()
                       if sec['sh_type'] == 'SHT_REL' and sec['sh_info'] in where
                       for r in sec.iter_relocations()]
                loaded.append((syms, rel))
        made = {}
        for syms, rel in loaded:
            for p, kind, n in rel:
                name, v = syms[n]
                if v is None and name:
                    if name in exported:
                        v = exported[name]
                    else:
                        v = made[name] = made.get(name) or self.outside(name)
                self.relocate(p, kind, v or 0)

    def outside(self, name):
        """The address of something the modules take from the kernel."""
        if name in ('jiffies', '__stack_chk_guard', 'kmalloc_caches', 'SPI_SEM', 'pcmResetWq',
                    'arm_dma_ops', 'param_ops_int', 'param_ops_bool', '__this_module'):
            return self.alloc(256)
        if name == 'arm_delay_ops':
            v, fn = self.alloc(64), self.new_stub('udelay')
            for k in range(3):
                self.w32(v + 4 * k, fn)
            return v
        return self.new_stub(name)

    def read(self, a):
        a &= 0x1fffffff
        if WRAP <= a < WRAP + 0x10 and self.mode == 5 and self.answers:
            return self.chip.reg(a - WRAP)
        if a == WRAP + 8 or a == WRAP + 0x2008:
            return 7                        # nobody there: sent, and rubbish received
        return super().read(a)

    def write(self, a, v):
        a &= 0x1fffffff
        why = pins_16(a, self.read(a) if a < WRAP or a >= WRAP + 0x10 else 0, v)
        if why:
            self.reach.append('%08x = %08x: %s' % (a, v, why))
        if a == SCU + 0x94:
            self.mode = v & 15
        if a == SCU + 0x834 and v & 0x11:   # the wrapper's resets
            self.chip.reset()
        self.regs[a] = v
        if WRAP <= a < WRAP + 0x10 and self.mode == 5 and self.answers:
            self.chip.reg(a - WRAP, v)
            if a == WRAP:
                self.log.append(('W', a, v))
            return
        self.log.append(('W', a, v))

    def import_(self, name):
        a = self.arg
        if name == 'GET_HIR':
            return self.hir
        if name == 'regReadArm':
            return self.read(a(0))
        if name == 'regWriteArm':
            return self.write(a(0), a(1))
        if name in ('get_pcm_irq', 'get_pcm_dev'):
            return self.alloc(1024) if name.endswith('dev') else 28
        if name == 'kmem_cache_alloc':
            return self.alloc(1024)
        if name == 'dma_alloc_attrs':
            v = self.alloc(a(1))
            self.w32(a(2), v & 0x0fffffff | 0x80000000)
            return v
        if name == 'delay1us':
            return self.log.append(('D', a(0)))
        if name == 'strncpy':
            text = bytes(self.u.mem_read(a(1), a(2))).split(b'\0')[0]
            self.u.mem_write(a(0), text + b'\0')
            return a(0)
        if name == '__stack_chk_fail':
            raise SystemExit('the stack is broken')
        if name in ('__register_chrdev', 'request_threaded_irq', 'tasklet_init', 'printk',
                    'GET_IS_FPGA', 'IsPcm2Only', 'GET_Log_level'):
            return 0
        return super().import_(name)


def text(log):
    """The log as lines: register writes, what goes to the chip, longer waits."""
    out = []
    for x in log:
        if x[0] == 'W':
            out.append('W %08x %08x' % x[1:])
        elif x[0] == 'chip':
            out.append('  chip %s' % x[1])
        elif x[0] == 'D' and x[1] >= 1000:
            out.append('D %d' % x[1])
    short, last, n = [], None, 0
    for line in out + [None]:               # the same line many times
        if line == last:
            n += 1
            continue
        if last:
            short.append(last + (' (%d times)' % n if n > 1 else ''))
        last, n = line, 1
    return short


def stock(state):
    """Stock's start of the phone side, as in its log on the router."""
    m = Machine(state, [MODULES + '/pcm1.ko', MODULES + '/spi.ko'])
    parts = []
    for title, fn, args in (
            ('pcm1.ko, init: clock, pins, PCM block', 'init_module', ()),      # the first one loaded
            ('spi.ko: is a chip there that speaks ZSI', 'SPI_slic_check', (0, ZSI, 0)),
            ('spi.ko: is a chip there that speaks ISI', 'SPI_slic_check', (1, ISI, 0)),
            ('spi.ko: is a chip there that speaks CSI', 'SPI_slic_check', (2, CSI, 0))):
        m.log.clear()
        m.call(fn, *args)
        m.chip.flush()
        log = [(x[0], x[1], x[2] & 0x13ff13ff) if x[0] == 'W' and x[1] in SLOTS else x for x in m.log]
        parts.append((title, text(log)))
    found = bytes(m.u.mem_read(m.sym['slic_type'], 16)).split(b'\0')[0]
    if found != b'pef31001':
        raise SystemExit('stock takes the chip for %r' % found)
    return m, parts


def tripwire():
    """Does pins_16() see it when stock does reach for GPIO 16? With another chip
    (stock's GET_HIR() 10) its reset is a pulse on that pin, and a second line
    chip needs the pin group pcm2."""
    m = Machine(0, [MODULES + '/pcm1.ko', MODULES + '/spi.ko'])
    m.call('SPI_slic_check', 2, CSI, 1)
    second = any('pcm2' in x for x in m.reach)
    m = Machine(0, [MODULES + '/pcm1.ko', MODULES + '/spi.ko'])
    m.hir = 10
    m.w32(m.sym['CSI_reset_gpio'], 16)
    m.call('SPI_Reset', CSI)
    return second and any('GPIO 16' in x for x in m.reach)


class Ours(Machine):
    """en75xx-pcm.ko and en75xx-isi-spi.ko, with just enough of a kernel around."""
    # reset lines of the device tree: bits of 0x1fb00834 (Linux, clk-en7523.c)
    RESETS = {'EN7523_PCM_SPIWP_RST': 4, 'EN7523_PCM1_ZSI_ISI_RST': 0, 'EN7523_PCM2_ZSI_ISI_RST': 17,
              'EN7523_PCM1_RST': 11}

    def __init__(self, state, where):
        self.window, self.match, self.lines, self.priv, self.host = {}, 0, [], 0, 0
        super().__init__(state, [where + '/%s.ko' % m for m in ('en75xx-lec', 'en75xx-pcm', 'en75xx-isi-spi')])
        self.u.mmio_map(0xbf000000, 0x1000000, lambda u, o, s, d: self.read(0xbf000000 + o), None,
                        lambda u, o, s, v, d: self.write(0xbf000000 + o, v), None)
        with open(glob.glob(TOP + '/device/openwrt-patches/*-phone-nodes-switched-off.patch')[0]) as fh:
            self.dts = '\n'.join(x[1:] for x in fh.read().split('\n') if x[:1] == '+')

    def node(self, name):
        body = self.dts[self.dts.index(name + ' {'):]
        return body[:re.search(r'\n\t};', body).start()]

    def numbers(self, prop):
        m = re.search(r'\n\t+%s = (<[^;]*>);' % re.escape(prop), self.body)
        return [int(x, 0) for x in re.findall(r'\b(?:0x)?[0-9a-f]+\b', m[1])] if m else None

    def probe(self, name, data, fn):
        """The driver finds its node."""
        self.body = body = self.node(name)
        names = re.findall(r'"([^"]*)"', re.search(r'reg-names = ([^;]*);', body)[1])
        self.window = dict(zip(names, self.numbers('reg')[::2]))
        self.lines = [self.RESETS[x] for x in re.findall(r'EN7523_\w+_RST', body)]
        self.match = self.sym[data]
        device, node = self.alloc(4096), self.alloc(4096)
        for i in range(0, 4096, 4):         # device.of_node, wherever that is
            self.w32(device + i, node)
        self.call(fn, device)
        if self.u.reg_read(self.arm.UC_ARM_REG_R0):
            raise SystemExit('%s does not start' % fn)

    def cstr(self, a):
        return bytes(self.u.mem_read(a, 64)).split(b'\0')[0].decode('latin1')

    def import_(self, name):
        a = self.arg
        if name == 'of_device_get_match_data':
            return self.match
        if name == 'devm_kmalloc':
            self.priv = self.alloc(a(1))
            return self.priv
        if name == '__devm_spi_alloc_controller':
            # wherever the driver looks for its own data in there, it finds them
            self.host, self.priv = self.alloc(4096), self.alloc(a(1))
            for i in range(0, 4096, 4):
                self.w32(self.host + i, self.priv)
            return self.host
        if name == 'devm_platform_ioremap_resource_byname':
            return self.window[self.cstr(a(1))] | 0xa0000000
        if name == 'platform_get_resource_byname':
            v = self.alloc(64)
            self.w32(v, self.window[self.cstr(a(2))])
            self.w32(v + 4, self.window[self.cstr(a(2))] + 0xfff)
            return v
        if name == 'devm_ioremap':
            return a(1) | 0xa0000000
        if name == 'of_find_property':          # airoha,scu or airoha,chip-scu
            return int(self.cstr(a(1)) in self.body)
        if name == 'syscon_regmap_lookup_by_phandle':
            if self.cstr(a(1)) != 'airoha,chip-scu' or 'airoha,chip-scu = <&scu>;' not in self.body:
                raise SystemExit('which registers are %s?' % self.cstr(a(1)))
            return self.alloc(64)
        if name == 'regmap_read':
            self.w32(a(2), self.read(CHIP_SCU + a(1)))
            return 0
        if name == 'regmap_write':
            return self.write(CHIP_SCU + a(1), a(2))
        if name == 'regmap_update_bits_base':
            old = self.read(CHIP_SCU + a(1))
            return self.write(CHIP_SCU + a(1), old & ~a(2) | a(3) & a(2))
        if name in ('devm_reset_control_array_get', '__devm_reset_control_get'):
            return 0x100
        if name == 'reset_control_reset':
            return -524                         # that controller cannot
        if name in ('reset_control_assert', 'reset_control_deassert'):
            for b in self.lines:
                old = self.read(SCU + 0x834)
                self.write(SCU + 0x834, old | 1 << b if name.endswith('_assert') else old & ~(1 << b))
            return 0
        if name == 'usleep_range_state':
            return self.log.append(('D', a(0)))
        if name in ('dev_err_probe', '_dev_err', '_dev_warn'):
            raise SystemExit('our driver says: ' + self.cstr(a(2) if name == 'dev_err_probe' else a(1)))
        if name == 'device_property_read_u32_array':
            v = self.numbers(self.cstr(a(1)))
            if v is None:
                return -22
            for i, x in enumerate(v):
                self.w32(a(2) + 4 * i, x)
            return 0
        if name == 'device_property_read_bool':
            return int(self.cstr(a(1)) + ';' in self.body)
        if name == 'dmam_alloc_attrs':
            v = self.alloc(a(1))
            self.w32(a(2), v & 0x0fffffff | 0x80000000)
            return v
        if name == 'platform_get_irq_optional':
            return 40
        if name in ('_dev_info', '__kfifo_alloc', '_raw_spin_lock_irqsave'):
            return 0
        return super().import_(name)

    def message(self, tx, rx=0):
        """One message of the chip's driver: these bytes, then read so many."""
        self.call('en75xx_serial_prepare_message', self.host, 0)
        buf, xfer = self.alloc(256), self.alloc(256)
        self.u.mem_write(buf, tx)
        for tx_buf, rx_buf, n in ((buf, 0, len(tx)), (0, buf, rx)):
            for i, v in enumerate((tx_buf, rx_buf, n)):     # struct spi_transfer
                self.w32(xfer + 4 * i, v)
            if n:
                self.call('en75xx_isi_spi_transfer_one', self.host, self.alloc(4096), xfer)
                if self.u.reg_read(self.arm.UC_ARM_REG_R0):
                    raise SystemExit('our transport: no answer')
        return bytes(self.u.mem_read(buf, rx)) if rx else b''


def ours(state, where):
    m = Ours(state, where)
    m.probe('pcm@1fbd0000', 'en7523_pcm_data', 'en75xx_pcm_probe')
    pcm = m.priv
    m.probe('spi@1fbd1000', 'en7523_csi_quirks', 'en75xx_isi_spi_probe')
    m.call('en75xx_pcm_iface_kick', pcm)
    bring_up = list(m.log)
    # the same bytes as stock: set up, three words to throw away, then "your version"
    m.log.clear()
    for x in '7e06 0006 0006', '7e08 0801 0801', '7e0a 0300 0300':
        m.message(bytes.fromhex(x))
    for _ in range(3):
        m.message(bytes.fromhex('be14'), 10)
    m.message(bytes.fromhex('7e14 8600e60c'))
    m.message(bytes.fromhex('be14'), 10)
    said = m.message(bytes.fromhex('be14'), 10)
    m.chip.flush()
    if said[1:5] != VERSION:
        raise SystemExit('our transport reads %s, not what the chip said' % said.hex())
    return m, bring_up, m.log


def last(log):
    """What each register holds at the end, and what was ever set in the resets."""
    regs, pulsed = {}, 0
    for x in log:
        if x[0] == 'W':
            regs[x[1]] = x[2]
            pulsed |= x[2] if x[1] == SCU + 0x834 else 0
    return regs, pulsed


# Bits that say nothing in a comparison when they were set before: which, and why.
# What exists in the PCM block is from the maker's own list of its registers (the
# driver's en75xx_pcm_regs.h).
IGNORE = {
    PCM: (0x0980e0c0, 'stock leaves these bits as it finds them, we clear them'),
    CHIP_SCU + 0x1d0: (~0xc01, 'stock clears the other bits, we leave them'),
    **{a: (~0x13ff13ff, 'bits that do not exist') for a in SLOTS},
}
# Registers that both write and that end up different: ours, stock's, the bits, why.
DIFFER = {
    **{PCM + r + 4 * i: (0x10301020 + i * 0x200020, 0x10101000 + i * 0x200020, 0x13ff13ff,
                         'time slots: our channel 0 is at bit 32, stock\'s at bit 0')
       for r in (4, 0x14) for i in range(4)},
    PCM + 0x28: (0, 0x5828, ~0, 'interrupts: ours go on when sound starts'),
    PCM + 0x40: (0, 1, 3, 'DMA: ours goes on when sound starts'),
}


def cared(a, state):
    """The bits of a register that count. With 0 everywhere at the start all that exist do."""
    return ~IGNORE.get(a, (0,))[0] & 0xffffffff if state or a in SLOTS else 0xffffffff


def differences(mine, his, state):
    """Every register that both wrote: what is not as DIFFER says, and how many are equal."""
    bad, same = [], 0
    for a in sorted(set(mine) & set(his)):
        our, their, bits, why = DIFFER.get(a, (0, 0, 0, ''))
        if a in DIFFER and (mine[a] & bits, his[a] & bits) != (our, their):
            bad.append('%08x ends as %08x, with stock as %08x: not the difference we know (%s)' % (
                a, mine[a], his[a], why))
        elif (mine[a] ^ his[a]) & cared(a, state) & ~bits:
            bad.append('%08x ends as %08x, with stock as %08x' % (a, mine[a], his[a]))
        elif a not in DIFFER:
            same += 1
    return bad + ['%08x is not written by both any more' % a for a in DIFFER if a not in mine or a not in his], same


def compare(state, where, theirs):
    """Our bring-up against stock's: the same registers, the same end."""
    bad = []
    m, bring_up, talk = ours(state, where)
    bad += ['our modules: ' + x for x in m.reach]
    mine, my_pulses = last(bring_up)
    his, his_pulses = last(theirs)
    for a in mine:
        if a not in his and a != PCM + 0x24:            # acknowledges its interrupts
            bad.append('we write %08x, stock does not' % a)
    wrong, same = differences(mine, his, state)
    bad += wrong
    # does it see a difference? One bit in one register at a time
    for a in set(mine) & set(his):
        for bit in range(32):
            if cared(a, state) >> bit & 1 and not differences({**mine, a: mine[a] ^ 1 << bit}, his, state)[0]:
                bad.append('a change of %08x bit %d is not seen' % (a, bit))
    for a in (*(CHIP_SCU + r for r in (0x1d0, 0x214, 0x264, 0x2d0)), SCU + 0x94, SCU + 0x834, PCM, WRAP + 0x10):
        if a not in mine or a not in his:
            bad.append('%08x is not written by both' % a)
    if state == 0 and my_pulses != his_pulses:
        bad.append('resets: we pulse %08x, stock %08x' % (my_pulses, his_pulses))
    if {x[2] for x in talk if x[0] == 'W'} != {his[WRAP]}:
        bad.append('the setting of the transport before a message is not stock\'s')
    return bad, same, sorted(set(his) - set(mine) - {x[1] for x in talk if x[0] == 'W'})


def main():
    args = sys.argv[1:]
    if not os.path.isfile(MODULES + '/spi.ko'):
        print('stock phone modules: SKIPPED (no backup here)')
        return 0
    try:
        import elftools         # noqa: F401
        import unicorn          # noqa: F401
    except ImportError as e:
        print('stock phone modules: SKIPPED (%s)' % e)
        return 0
    bad, runs = [], []
    for state in range(3):
        m, parts = stock(state)
        bad += ['stock: ' + x for x in m.reach]
        runs.append((m, parts))
    if not tripwire():
        bad.append('the check for GPIO 16 sees nothing where it has to')
    lines = ['# Stock pcm1.ko and spi.ko of the GX Group MT41P: from the start to the chip\'s',
             '# identity. W address value, registers 0 at the start; D microseconds. The',
             '# slots (1fbd0004 and so on) without the bits that do not exist.',
             '# Register writes recorded while the stock driver ran in an emulator on a PC, with',
             '# made-up numbers. It contains no code of the firmware.',
             '# Made by tests/phone-stock.py.']
    for title, part in runs[0][1]:
        lines += ['# ' + title] + part
    want = '\n'.join(lines) + '\n'
    if '--print' in args:
        sys.stdout.write(want)
        return 0
    with open(LIST) as fh:
        if fh.read() != want:
            bad.append('the list in %s is not what stock does' % LIST)
    if args[:1] == ['--ours']:
        for state in range(3):
            # everything stock wrote since it started, in one piece
            m = Machine(state, [MODULES + '/pcm1.ko', MODULES + '/spi.ko'])
            m.call('init_module')
            m.call('SPI_slic_check', 2, CSI, 0)
            wrong, same, only = compare(state, args[1], m.log)
            bad += wrong
    for x in bad:
        print('FAIL ' + x)
    if not bad:
        print('phone: the list is what stock does, GPIO 16 is left alone')
    if not bad and args[:1] == ['--ours']:
        print('of the %d registers that stock and our modules both write, %d end up the same. On purpose not:' % (
            same + len(DIFFER), same))
        for why in dict.fromkeys(x[3] for x in DIFFER.values()):
            print('  %s: %s' % (' '.join('%08x' % a for a in DIFFER if DIFFER[a][3] == why), why))
        print('and not compared in them, when something was there before:')
        for a, (bits, why) in IGNORE.items():
            if a not in SLOTS:
                print('  %08x bits %08x: %s' % (a, bits & 0xffffffff, why))
        print('only stock writes: ' + ' '.join('%08x' % a for a in only))
    return bool(bad)


if __name__ == '__main__':
    sys.exit(main())
