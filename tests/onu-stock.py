#!/usr/bin/env python3
"""How stock registers on a GPON: its writes to the MAC, the PHY, the frame
engine's port for the fibre and the QDMA of that side.

Runs the stock modules xpon.ko, phy.ko, fe_core.ko and qdma_wan.ko in an
emulator (unicorn) through a made-up registration: start, serial number, O1 to
O5, the management channel, one T-CONT, one GEM port. Every number in it (serial
number, ONU-ID, ports, delays) is invented. Nothing here reaches a router.
Before that, what stock does with the laser's pin when it starts the connection.

    tests/onu-stock.py                    compare with tests/onu-stock.trace
    tests/onu-stock.py --print > FILE     make that list

It also runs the parent's arithmetic for the sending time (onu-timing.h, written
for the EN7528) next to this chip's stock code, and the message words that stock
puts in front of a frame. The parent has two ways for a change of that time in O5,
and its default is not stock's: see timing(). And it looks which registers of the
MAC the parent's driver uses that this chip's stock does not.

notes/internet-over-fibre.md uses the list. Needs python-unicorn,
python-pyelftools, cc and the flash backup, which is not in git: skipped without
them. MT41P_PHY_KO (the other modules lie beside it) and MT41P_PARENT name other
places.
"""
import ctypes
import importlib.util
import os
import random
import re
import struct
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location('fibre_stock', HERE + '/fibre-stock.py')
base = importlib.util.module_from_spec(spec)
spec.loader.exec_module(base)

WANT = HERE + '/onu-stock.trace'
TIMING = base.PARENT + '/packages/g2425g-gpon-onu/src'
DRIVER = TIMING + '/gpon-onu-hw.c'
MAC, FE, QDMA = 0x1fb64000, 0x1fb50000, 0x1fb56000
PLACES = (('MAC', MAC, 0x1000), ('PHY', 0x1faf0000, 0x5000), ('SCU', base.SCU, 0x1000),
          ('CHIPSCU', base.CHIP_SCU, 0x1000), ('FE', FE, 0x4000), ('QDMA', QDMA, 0x2000))
PHY_HOOK, QDMA_HOOK, FE_HOOK = 26, 17, 19

# T-CONT and GEM tables answer "done" at once, the PLOAM queue has room
READS = {MAC + 0x044: lambda v: v | 0x80000001, MAC + 0x120: lambda v: v | 0x40000000,
         MAC + 0x050: lambda v: 0x120012, MAC + 0x184: lambda v: 0x80000000}
HELPERS = {'SCU_RSTCTRL1': base.SCU + 0x834, 'SSR3': base.SCU + 0x94}


class Onu(base.Stock):
    def __init__(self, state):
        self.hooks, self.data = {}, {}
        super().__init__(state)
        priv = self.alloc(0x10000)
        self.w32(priv, QDMA)
        self.w32(self.data['gpQdmaPriv'], priv)

    # all four modules in one memory; the later ones see the earlier ones' names
    def load(self):
        from elftools.elf.elffile import ELFFile
        at, here = base.CODE, os.path.dirname(base.KO)
        for name in ('phy', 'fe_core', 'qdma_wan', 'xpon'):
            with open('%s/%s.ko' % (here, name), 'rb') as fh:
                at = self.load_one(ELFFile(fh), at)
        # __ECNT_HOOK(main, sub, data) is a call to whoever registered for main:
        #   mov r0, r2; ldr pc, [pc, #-4]; <address, filled in when it is called>
        self.u.mem_write(self.jump, bytes.fromhex('0200a0e104f01fe5'))
        self.u.hook_add(self.uc.UC_HOOK_CODE, self.hook, begin=self.jump, end=self.jump)
        self.hooks[QDMA_HOOK] = self.sym['ecnt_qdma_wan_hook']
        self.hooks[FE_HOOK] = self.sym['ecnt_fe_api_hook']

    def load_one(self, elf, at):
        import unicorn
        self.uc = unicorn
        where, sec = {}, list(elf.iter_sections())
        for i, s in enumerate(sec):
            if s['sh_flags'] & 2 and s['sh_size']:
                at = (at + 63) & ~63
                where[i] = at
                if s['sh_type'] != 'SHT_NOBITS':
                    self.u.mem_write(at, s.data())
                at += s['sh_size']
        if at > base.STUBS or at > base.CODE + 0x200000:
            raise SystemExit('the modules do not fit')
        rel = [(s, r) for s in sec if s['sh_type'] == 'SHT_REL' and s['sh_info'] in where
               for r in s.iter_relocations()]
        called = {r['r_info_sym'] for _s, r in rel if r['r_info_type'] in (28, 29)}
        val = []
        for n, s in enumerate(elf.get_section_by_name('.symtab').iter_symbols()):
            shn = s['st_shndx']
            if shn == 'SHN_UNDEF' and s.name:
                if s.name in self.sym:
                    v = self.sym[s.name]
                elif s.name == '__ECNT_HOOK':
                    v = self.jump = base.STUBS + 0x1f0000
                elif s.name == 'arm_delay_ops':
                    v, fn = self.alloc(64), self.new_stub('udelay')
                    for k in range(3):
                        self.w32(v + 4 * k, fn)
                elif n in called:
                    v = self.new_stub(s.name)
                else:                       # a variable of the kernel: 0
                    v = self.data.setdefault(s.name, 0) or self.alloc(256)
                    self.data[s.name] = v
            else:
                v = where.get(shn, 0) + s['st_value'] if isinstance(shn, int) else 0
                if shn in where and s['st_info']['type'] == 'STT_FUNC':
                    self.sym.setdefault(s.name, v)
                elif shn in where and s['st_info']['type'] == 'STT_OBJECT':
                    self.data.setdefault(s.name, v)
            val.append(v)
        for s, r in rel:
            self.relocate(where[s['sh_info']] + r['r_offset'], r['r_info_type'], val[r['r_info_sym']])
        return at

    def hook(self, _uc, _addr, _size, _data):
        self.w32(self.jump + 8, self.hooks.get(self.arg(0), self.nobody))

    def read(self, a):
        v = super().read(a)
        fix = READS.get(a & 0x1fffffff)
        return fix(v) if fix else v

    def write(self, a, v):
        old = super().read(a)
        super().write(a, v & 0xffffffff)
        self.log[-1] += (old,)

    def import_(self, name):
        a = self.arg
        if name == 'get_xpon_data':         # an offset in the block with both MACs
            return self.read(0x1fb60000 + a(0))
        if name == 'set_xpon_data':
            return self.write(0x1fb60000 + a(0), a(1))
        if name == 'get_frame_engine_data':
            return self.read(a(0))
        if name == 'set_frame_engine_data':
            return self.write(a(0), a(1))
        if name[:4] in ('GET_', 'SET_') and name[4:] in HELPERS:
            reg = HELPERS[name[4:]]
            return self.read(reg) if name[0] == 'G' else self.write(reg, a(0))
        if name == 'GET_HIR':
            return 12                       # this chip, as the stock kernel says
        if name == 'ecnt_register_hook':
            self.hooks[self.r32(a(0) + 0x1c)] = self.r32(a(0) + 0x18)
            return 0
        if name in ('kmem_cache_alloc', 'alloc_netdev_mqs', 'cdev_alloc', '__alloc_skb',
                    '__netdev_alloc_skb', 'skb_copy', 'kmalloc_order'):
            return self.alloc(0x2000)
        if name == 'memcmp':
            x, y = (bytes(self.u.mem_read(a(i), a(2))) for i in (0, 1))
            return (x > y) - (x < y)
        if name in ('_set_bit', '_clear_bit', '_test_and_set_bit'):
            at, bit = a(1) + a(0) // 32 * 4, 1 << a(0) % 32
            old = self.r32(at)
            self.w32(at, old & ~bit if name == '_clear_bit' else old | bit)
            return int(bool(old & bit))
        if name in ('__aeabi_idiv', '__aeabi_uidivmod', '__aeabi_idivmod'):
            return a(0) // a(1) if a(1) else 0      # the numbers here are small and positive
        return super().import_(name)

    def call(self, name, *args):
        for i, v in enumerate(args[4:]):
            self.w32(base.STACK + 0x100000 + 4 * i, v)
        super().call(name, *args)
        return self.u.reg_read(self.arm.UC_ARM_REG_R0)

    def ploam(self, name, *octets):
        m = self.alloc(16)
        self.u.mem_write(m, bytes(octets) + bytes(12 - len(octets)))
        return self.call('ploam_recv_' + name, m)

    def variable(self, name):
        return self.r32(self.data[name])


SN = tuple(range(1, 9))
SYNC = MAC + 0x35c          # bits 1:0 come from the hardware; stock computes with them


def start(state):
    e = Onu(state)
    e.nobody = e.new_stub('nobody')
    idle = e.new_stub('no netdev')      # the network interfaces: not needed here
    e.u.mem_write(e.sym['pwan_create_net_interface'],
                  bytes.fromhex('04f01fe5') + struct.pack('<I', idle))
    e.call('pon_phy_init')
    e.call('xpondrv_init')
    e.log.clear()
    return e


def move(sync):
    """A second Ranging_Time, 7 bits later, as SYNC says it. Then all as before it."""
    def run(e):
        kept = dict(e.regs), [(a, bytes(e.u.mem_read(a, 0x200000))) for a in (base.CODE, base.HEAP)]
        e.regs[SYNC] = sync
        try:
            e.ploam('ranging_time', 5, 4, 0, 0, 1, 0x23, 0x4c)
        finally:
            e.regs = kept[0]
            for a, b in kept[1]:
                e.u.mem_write(a, b)
    return run


STEPS = (
    ('MAC reset: stop', lambda e: e.call('gponDevResetCtrl', 1)),
    ('MAC reset: run', lambda e: e.call('gponDevResetCtrl', 0)),
    ('MAC set-up', lambda e: e.call('gpon_dev_init')),
    ('frame engine: every channel off', lambda e: e.call('feDevGdm2Cdm2Stop', 1)),
    ('frame engine: receive', lambda e: e.call('feDevGdm2Cdm2Stop', 0)),
    ('no Alloc-ID', lambda e: e.call('gponDevResetAllocId')),
    ('serial number', lambda e: (e.u.mem_write(e.variable('gpGponPriv') + 253, bytes(SN)),
                                 e.call('gponDevSetSerialNumber', e.variable('gpGponPriv') + 253))),
    ('state O1', lambda e: e.call('gpon_act_change_gpon_state', 1)),
    ('state O2', lambda e: e.call('gpon_act_change_gpon_state', 2)),
    # guard 32, T1 = T2 = 0, T3 pattern aa, delimiter ab5983, no extra delay
    ('Upstream_Overhead', lambda e: e.ploam('upstream_overhead', 255, 1, 32, 0, 0, 0xaa,
                                            0xab, 0x59, 0x83, 0x20, 0, 0)),
    ('Extended_Burst_Length 70, 25', lambda e: e.ploam('extended_burst_length', 255, 20, 70, 25)),
    ('Assign_ONU-ID 5', lambda e: e.ploam('assign_onu_id', 255, 3, 5, *SN)),
    ('Ranging_Time 0x12345', lambda e: e.ploam('ranging_time', 5, 4, 0, 0, 1, 0x23, 0x45)),
    *(('Ranging_Time 0x1234c when MAC+35c reads %d' % n, move(n)) for n in range(4)),
    ('Configure_Port-ID 5', lambda e: e.ploam('config_port_id', 5, 14, 1, 0, 0x50)),
    ('Encrypted_Port-ID 5', lambda e: e.ploam('encrypt_port_id', 5, 8, 3, 0, 0x50)),
    ('Assign_Alloc-ID 0x101', lambda e: e.ploam('assign_alloc_id', 5, 10, 0x10, 0x10, 1)),
    ('a T-CONT for 0x101', lambda e: e.call('gwan_create_new_tcont', 0x101)),
    ('GEM port 0x123 on it', lambda e: e.call('gwan_create_new_gemport', 0x123, 0x101, 0, 0, 0, 0)),
    ('buffer limits', lambda e: e.call('gpon_set_qdma_tx_buf_timer_expires')),
    ('Request_Key', lambda e: e.ploam('request_key', 5, 13)),
    ('Key_Switching_Time', lambda e: e.ploam('key_switch_time', 5, 19, 0, 0x12, 0x34, 0x56)),
)
CHANNEL_MAPS = {FE + 0x1524, FE + 0x1528, FE + 0x140c}
LAMPS = {42: 'GPIO 16'}     # stock's "on" is high, the laser held off
GROUP = base.CHIP_SCU + 0x218       # bit 0: the pin group "pon"
# Bits that stock means, where it is not the whole word. The key is random. For 0x084
# stock sets bit 0 in a variable that it never filled, and writes all of it.
MEANT = {**{MAC + 0x074 + 4 * i: 0 for i in range(4)}, MAC + 0x084: 1}
TO_OLT = MAC + 0x054                                # three words for each message


def place(a):
    for name, at, size in PLACES:
        if at <= a < at + size:
            return '%s+%03x' % (name, a - at)
    return '%08x' % a


def step(e, run):
    """The step's writes, each with what was there before it and before the step.
    A channel map written bit by bit counts once."""
    e.log.clear()
    # what an earlier call left on the stack is not a value of stock's
    e.u.mem_write(base.STACK + 0xf8000, bytes((0, 255, 0x5a)[e.state:e.state + 1]) * 0x8000)
    failed = ''
    try:
        run(e)
    except Exception as x:              # after its last write stock wakes a thread that is not here
        failed = str(x)
    out, first = [], {}
    for x in e.log:
        if x[0] == 'W':
            x += (first.setdefault(x[1], x[3]),)
            if out and out[-1][:2] == x[:2] and x[1] in CHANNEL_MAPS:
                x = x[:3] + out.pop()[3:]
            out.append(x)
        elif x[0] in ('ledTurnOn', 'ledTurnOff') and x[1] in LAMPS:
            out.append(x)
    return out, failed


def pin(e):
    """The start of the connection: only the laser's pin and its group."""
    mode = e.variable('gpPhyData') + 24
    e.u.mem_write(mode, bytes([e.u.mem_read(mode, 1)[0] & ~0x78 | 1 << 3]))     # GPON
    # "power wanted" is on by then. The calibration at the start left it so: in the
    # router's log the pin goes low right after the reset
    e.w32(e.variable('gpPhyPriv') + 180, 1)
    e.log.clear()
    e.call('xmcs_set_connection_start', 1)
    e.log.append('and then, in a thread:')
    e.call('handle_xpon_daemon_job_gpon_dev_reset')
    out = []
    for x in e.log:
        if isinstance(x, str):
            out.append(x)
        elif x[0] in ('ledTurnOn', 'ledTurnOff') and x[1] in LAMPS:
            out.append('%s %s' % (LAMPS[x[1]], 'low' if x[0] == 'ledTurnOff' else 'high'))
        elif x[:2] == ('W', GROUP):
            out.append('group "pon" %s' % ('on' if x[2] & 1 else 'off'))
    return out


def trace():
    pins = [pin(start(s)) for s in range(3)]
    if pins[0] != pins[1] or pins[0] != pins[2]:
        raise SystemExit("the laser's pin at the start depends on the register values")
    runs = [start(s) for s in range(3)]
    out = ['# Stock of the GX Group MT41P, chip EN7523: a registration on a GPON, on paper.',
           '# Register writes recorded while the stock driver ran in an emulator on a PC, with',
           '# made-up numbers. It contains no code of the firmware.',
           '# Each write as "register = value & known bits". A bit that is not known kept',
           '# or got back what was there (checked). Two exceptions: the key is random, and in',
           '# MAC+084 stock sets only bit 0 and writes leftovers in the others.',
           '# MAC+35c comes from the hardware. The step that depends on it is here once for',
           '# each value, always after the first Ranging_Time. In that step our driver does',
           '# NOT do the same: notes/internet-over-fibre.md, step 5.',
           '# Made by tests/onu-stock.py.',
           "== start of the connection: only the laser's pin and its group"] + pins[0]
    for name, run in STEPS:
        res = [step(e, run) for e in runs]
        if len({tuple(x[:2] for x in r) for r, _f in res}) != 1:
            raise SystemExit('%s: the order depends on the register values' % name)
        out.append('== ' + name + (' (breaks off after these)' if res[0][1] else ''))
        told = sum(x[1] == TO_OLT for x in res[0][0])
        for x in zip(*[[x for x in r if x[1] != TO_OLT] for r, _f in res]):
            if x[0][0] != 'W':
                out.append('%s %s' % (LAMPS[x[0][1]], 'low' if x[0][0] == 'ledTurnOff' else 'high'))
                continue
            zero, ones = x[0][2], x[1][2]
            meant = MEANT.get(x[0][1], 0xffffffff)
            known = ~(zero ^ ones) & meant
            if x[2][2] & known != zero & known:
                raise SystemExit('%s: %s is computed from what was there' % (name, place(x[0][1])))
            if any((y[2] ^ y[3]) & meant & ~known and (y[2] ^ y[4]) & meant & ~known for y in x):
                raise SystemExit('%s: a bit of %s depends on another register' % (name, place(x[0][1])))
            out.append('%s = %08x & %08x' % (place(x[0][1]), zero & known, known))
        if told:
            out.append('%s: %d words to the OLT' % (place(TO_OLT), told))
    return '\n'.join(out) + '\n', runs[0]


def words(e):
    """What stock writes in front of a frame it sends."""
    bad, msg, skb, data, foe = [], e.alloc(64), e.alloc(1024), e.alloc(256), e.alloc(256)
    e.u.mem_write(data, bytes((0, 1, 0, 10)) + bytes(60))
    e.w32(skb + 0x54, 44)
    e.w32(skb + 0x1e0, data)
    e.w32(msg, 0), e.w32(msg + 4, 0)
    e.call('gwan_prepare_tx_message', msg, 1, skb, 0, foe)
    got = e.r32(msg), e.r32(msg + 4)
    # management: GEM port 29:14, bit 8 "OMCI", channel 7:3; port 2 of the frame engine
    if got != (5 << 14 | 1 << 8, 1 << 31 | 0x7f << 24 | 2 << 20 | 0x1f << 6 | 0x3f):
        bad.append('OMCI frame: %08x %08x' % got)
    # data on GEM port 0x123, T-CONT 1: the T-CONT is the channel, also in word 1. Its
    # meter and counters come from tables that are not here.
    wan = e.variable('gpWanPriv')
    entry = wan + 100 * (e.r32(wan + 0x5c + 2 * 0x123) & 0x7fff) + 0x205c
    e.w32(entry, e.r32(entry) & ~(0x1ff << 18))     # an interface: OMCI would name it
    e.w32(skb + 0xc0, 0x123 << 16)
    e.w32(msg, 0), e.w32(msg + 4, 0)
    r = e.call('gwan_prepare_tx_message', msg, 0, skb, 0, foe)
    got = e.r32(msg) & ~7, e.r32(msg + 4) & 0xff8000
    if r or got != (0x123 << 14 | 1 << 3, 2 << 20 | 1 << 15):
        bad.append('data frame: %d %08x %08x' % (r, *got))
    return bad


def timing():
    """The parent's onu_eqd_o5_stock() against this chip's ploam_eqd_adjustment().

    The parent's default is the other way, onu_eqd_split(): on a live line with an
    EN7528 stock's way moved the burst away from where the exchange had asked (its
    notes/research/gpon.md, 13.7). So for the list's second Ranging_Time also: by how
    many bits does each way move it, when the place is the MAC's delay + the PHY's?
    """
    e = start(0)
    p = e.variable('gpGponPriv')
    with tempfile.TemporaryDirectory() as d:
        with open(d + '/t.c', 'w') as fh:
            fh.write('#include "onu-timing.h"\n'
                     'void adjust(u32 *y, u32 *b, u32 s, int d) { onu_eqd_o5_stock(y, b, s, d); }\n'
                     'void split(u32 *y, u32 *b, u32 e) { onu_eqd_split(e, y, b); }\n')
        subprocess.run(['cc', '-O1', '-Wall', '-shared', '-fPIC', '-I', TIMING, '-I',
                        TIMING + '/../../g2425g-omci/src/include', '-o', d + '/t.so', d + '/t.c'],
                       check=True)
        lib = ctypes.CDLL(d + '/t.so')
        ours = lib.adjust
        rnd, bad = random.Random(1), []
        for _ in range(3000):
            old, delta = rnd.randrange(1 << 12, 1 << 22), rnd.randrange(-300, 301)
            sync, byte, bit = rnd.randrange(4), old & ~7, rnd.randrange(8)
            e.w32(p + 320, old), e.w32(p + 324, byte)
            e.u.mem_write(p + 328, bytes([bit]))
            e.regs[MAC + 0x35c] = sync
            e.call('ploam_eqd_adjustment', old + delta)
            stock = e.r32(p + 324), e.u.mem_read(p + 328, 1)[0]
            y, b = ctypes.c_uint32(byte), ctypes.c_uint32(bit)
            ours(ctypes.byref(y), ctypes.byref(b), sync, delta)
            if (y.value, b.value) != stock:
                bad.append((old, delta, sync, bit, stock, (y.value, b.value)))
        moved = []
        for sync in (0, 1, 2, 3, None):
            y, b = ctypes.c_uint32(0x12345 & ~7), ctypes.c_uint32(0x12345 & 7)
            if sync is None:
                lib.split(ctypes.byref(y), ctypes.byref(b), 0x1234c)
            else:
                ours(ctypes.byref(y), ctypes.byref(b), sync, 7)
            moved.append(y.value + b.value - 0x12345)
    return bad, moved


def registers():
    """What the parent's driver does to the MAC that this chip's stock never does.

    Stock's addresses: g_gpon_mac_reg_BASE, loaded, + 0x4000 + n, in r0 of a call.
    """
    from elftools.elf.elffile import ELFFile
    stock = set()
    with open(os.path.dirname(base.KO) + '/xpon.ko', 'rb') as fh:
        elf = ELFFile(fh)
        code, syms = elf.get_section_by_name('.text').data(), elf.get_section_by_name('.symtab')
        rel = {r['r_offset']: syms.get_symbol(r['r_info_sym']).name
               for r in elf.get_section_by_name('.rel.text').iter_relocations()}
    at = {}                                     # register -> n, or None: the variable itself
    for pc in range(0, len(code) - 3, 4):
        w, name = struct.unpack_from('<I', code, pc)[0], rel.get(pc)
        rd, rn = w >> 12 & 15, w >> 16 & 15
        if name == 'g_gpon_mac_reg_BASE':
            at[rd] = None
        elif w >> 20 == 0xe59 and rn in at and at[rn] is None and not w & 0xfff:    # ldr rd, [rn]
            at[rd] = -0x4000
        elif w >> 20 == 0xe28 and at.get(rn) is not None:                   # add rd, rn, #imm
            r = 2 * (w >> 8 & 15)
            at[rd] = at[rn] + (((w & 255) << 32 | w & 255) >> r & 0xffffffff)
        elif w & 0xfffffff0 == 0xe1a00000 | rd << 12 and w & 15 in at:      # mov rd, rm
            at[rd] = at[w & 15]
        elif name in ('get_xpon_data', 'set_xpon_data'):
            if at.get(0) is not None:
                stock.add((at[0], 'RW'[name[0] == 's']))
            at = {}
        elif w >> 26 & 3 < 2 and w >> 20 & 0xf9 != 0x11 and (w >> 26 & 3 == 0 or w >> 20 & 1):
            at.pop(rd, None)                    # something else is in it now
    with open(DRIVER) as fh:
        text = fh.read()
    value = dict(re.findall(r'#define\s+(GPON_\w+)\s+(0x[0-9a-f]+)', text))
    ours = set()
    for kind, reg in re.findall(r'\bmac_(rd|wr|rmw)\(o, (\w+)[^;]*?[,)]', text):
        reg = value.get(reg, reg)
        if reg.startswith('0x'):
            ours |= {(int(reg, 16), k) for k in {'rd': 'R', 'wr': 'W', 'rmw': 'RW'}[kind]}
    # the file `regs` reads a whole list of them
    regs = re.search(r'\bonu_regs_list\[\] = \{(.*?)\};', text, re.S).group(1)
    regs = re.findall(r'\b0x[0-9a-f]+\b', re.sub(r'/\*.*?\*/', '', regs, flags=re.S))
    ours |= {(int(reg, 16), 'R') for reg in regs}
    return len({a for a, _k in ours}), sorted(ours - stock)


# 0x240 and 0x244: onu_set_internal_delay(), before every O3. 0x3cc: with the driver's
# test parameter mac_3cc and in its file `regs`. In stock 0x3cc is only written, 0x240 only read.
NOT_IN_STOCK = [(0x240, 'W'), (0x244, 'R'), (0x3cc, 'R')]


def main():
    need = [os.path.dirname(base.KO) + '/%s.ko' % n for n in ('phy', 'xpon', 'fe_core', 'qdma_wan')]
    if not base.KO or not all(map(os.path.isfile, need)):
        print('stock xpon.ko: SKIPPED (no backup here)')
        return 0
    try:
        import elftools         # noqa: F401
        import unicorn          # noqa: F401
    except ImportError as x:
        print('stock xpon.ko: SKIPPED (%s)' % x)
        return 0
    text, e = trace()
    if '--print' in sys.argv[1:]:
        sys.stdout.write(text)
        return 0
    bad = 0
    with open(WANT) as fh:
        if fh.read() != text:
            print('FAIL stock xpon.ko: tests/onu-stock.trace is not what stock does')
            bad = 1
    for x in words(e):
        print('FAIL stock xpon.ko: %s' % x)
        bad = 1
    if os.path.isfile(TIMING + '/onu-timing.h'):
        t, moved = timing()
        if t:
            print('FAIL onu-timing.h: %d of 3000 differ from stock, first %s' % (len(t), t[0]))
            bad = 1
        # notes/internet-over-fibre.md, step 5, has these numbers
        if moved != [-9, -9, -9, 55, 7]:
            print('FAIL onu-timing.h: +7 bits asked, moved by %s' % moved)
            bad = 1
        with open(DRIVER) as fh:
            if 'static uint o5_eqd_mode = 1;' not in fh.read():
                print("FAIL gpon-onu-hw.c: its default for a change in O5 is another one now")
                bad = 1
        n, odd = registers()
        if odd != NOT_IN_STOCK:
            print('FAIL gpon-onu-hw.c: not in stock xpon.ko: %s' % ['%03x %s' % x for x in odd])
            bad = 1
    else:
        print('onu-timing.h: SKIPPED (%s is not there)' % TIMING)
    if not bad:
        print('stock xpon.ko: %d steps, %d writes as in the list' % (text.count('\n=='), text.count(' = ')))
    return bad


if __name__ == '__main__':
    sys.exit(main())
