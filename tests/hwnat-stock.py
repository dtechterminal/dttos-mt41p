#!/usr/bin/env python3
"""The table entries that stock's hardware NAT writes for the EN7523.

Runs PpeTxHandler() of the stock hw_nat.ko in an emulator (unicorn): it gets a
packet as it leaves for a socket, and fills in the entry that the chip has
prepared. All addresses here are made up. The result is a list for our own
driver's test, tests/hwnat-ppe/stock_entries.h.

    tests/hwnat-stock.py                    compare with the list
    tests/hwnat-stock.py --print > FILE     make the list
    tests/hwnat-stock.py --show             the fields of every entry

Needs python-unicorn, python-pyelftools and the flash backup, which is not in
git: skipped without them. MT41P_HWNAT_KO names another place.
"""
import glob
import importlib.util
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
TOP = os.path.dirname(HERE)
WANT = HERE + '/hwnat-ppe/stock_entries.h'
KO = os.environ.get('MT41P_HWNAT_KO') or next(iter(sorted(glob.glob(
    TOP + '/backups/flash-*/unpacked/rootfs2/lib/modules/*/hw_nat.ko'))), '')

HIR_EN7523 = 12         # the module's own number for this chip
SIZE = 64               # stock's entries; ours have 80 bytes
INDEX = 0x4123          # an entry in RAM
MAGIC_GE = 0x7275       # "goes out of a LAN socket"
REASON_BIND = 15        # "enough packets for an entry of its own"

# the same made-up addresses as in tests/hwnat-ppe/airoha_ppe_test.c
OUR_MAC = bytes.fromhex('02 11 22 33 44 55')
ISP_MAC = bytes.fromhex('02 66 77 88 99 aa')
PC_MAC = bytes.fromhex('02bbccddeeff')
SID = 0x1234
V4 = {'pc': 0xc0a8010a, 'wan': 0xcb007102, 'far': 0xc6336407}
V6 = {'pc': bytes.fromhex('2001 0db8 0000 0001 0000 0000 0000 0010'),
      'far': bytes.fromhex('2001 0db8 0000 0002 0000 0000 0000 0020')}
TOS = 0x28              # DSCP 10


def spec(name, base):
    s = importlib.util.spec_from_file_location(name, base)
    m = importlib.util.module_from_spec(s)
    s.loader.exec_module(m)
    return m


def csum(b):
    s = sum(struct.unpack('>%dH' % (len(b) // 2), b))
    while s >> 16:
        s = (s & 0xffff) + (s >> 16)
    return ~s & 0xffff


def packet(family, vlans, pppoe, up):
    """The UDP packet as it leaves, after NAT. vlans: (TPID, TCI) from the outside in."""
    sport, dport = (6000 if family == 4 else 5000, 443) if up else (443, 5000)
    l4 = struct.pack('>HHHH', sport, dport, 40, 0) + bytes(32)
    if family == 4:
        src, dst = (V4['wan'], V4['far']) if up else (V4['far'], V4['pc'])
        ip = struct.pack('>BBHHHBBHII', 0x45, TOS, 20 + len(l4), 7, 0, 63, 17, 0, src, dst)
        ip = ip[:10] + struct.pack('>H', csum(ip)) + ip[12:]
        etype, ppp = 0x0800, 0x0021
    else:
        src, dst = (V6['pc'], V6['far']) if up else (V6['far'], V6['pc'])
        ip = struct.pack('>IHBB', 6 << 28 | TOS << 20, len(l4), 17, 63) + src + dst
        etype, ppp = 0x86dd, 0x0057
    b = (ISP_MAC if up else PC_MAC) + OUR_MAC
    for tpid, tci in vlans:
        b += struct.pack('>HH', tpid, tci)
    if pppoe:
        b += struct.pack('>HBBHHH', 0x8864, 0x11, 0, SID, len(ip) + len(l4) + 2, ppp)
    else:
        b += struct.pack('>H', etype)
    return b + ip + l4


def unbound(family, up):
    """What the chip has put in for the packet as it came in."""
    w = [0] * (SIZE // 4)
    if family == 4:
        src, dst, sp, dp = ((V4['pc'], V4['far'], 5000, 443) if up else
                            (V4['far'], V4['wan'], 443, 6000))
        w[1:4] = [src, dst, sp << 16 | dp]
        kind = 0
    else:
        src, dst = (V6['pc'], V6['far']) if up else (V6['far'], V6['pc'])
        sp, dp = (5000, 443) if up else (443, 5000)
        w[1:10] = struct.unpack('>8I', src + dst) + (sp << 16 | dp,)
        kind = 5
    w[0] = 1 << 28 | kind << 25 | 1 << 30
    return w


# name, vlans from the outside in, PPPoE, to the provider?, socket of the switch
CASES = [('up', [], 0, 1, 3), ('down', [], 0, 0, 3), ('port0', [], 0, 1, 0),
         ('vlan', [(0x8100, 100)], 0, 1, 3),
         ('two vlans', [(0x8100, 200), (0x8100, 100)], 0, 1, 3),
         ('pppoe', [], 1, 1, 3), ('vlan pppoe', [(0x8100, 100)], 1, 1, 3)]
# our flow table knows neither of these two, so they are only for --show
MORE = [('vlan with priority 5', [(0x8100, 5 << 13 | 100)], 0, 1, 3),
        ('vlan 88a8', [(0x88a8, 100)], 0, 1, 3)]


class HwNat(spec('fibre_stock', HERE + '/fibre-stock.py').Stock):
    """hw_nat.ko with a kernel of stubs."""

    def __init__(self):
        self.data = data_symbols()
        self.shrink, self.fe, self.said = [], {}, []
        super().__init__(0)
        self.sym.update(self.data_at)
        self.table = self.alloc(0x100)
        # the entry's place is a fixed number of entries behind the base
        self.w32(self.sym['PpeFoeBase'], self.table - INDEX * SIZE)
        self.w32(self.sym['foe_ext'], self.alloc(64) - INDEX * 96)
        self.w32(self.sym['gPpeFoeSize'], SIZE)
        # not wanted here: the counters per WAN, and the multicast list after the entry
        for name in ('ecnt_ppe_get_meter_and_account_id_hook', 'ecnt_multicast_hwnat_learn_flow'):
            self.u.mem_write(self.sym[name], bytes.fromhex('1eff2fe1'))      # bx lr
        self.dev = self.alloc(4096)
        self.u.mem_write(self.dev, b'eth0.1\0')

    def new_stub(self, name):
        if name not in self.data:
            return super().new_stub(name)
        if not hasattr(self, 'data_at'):
            self.data_at = {}
        a = self.data_at[name] = self.alloc(64)
        return a

    def text(self, a):
        b = bytes(self.u.mem_read(a, 256))
        return b[:b.index(0)]

    def import_(self, name):
        a = self.arg
        if name == 'GET_HIR':
            return HIR_EN7523
        if name == 'get_frame_engine_data':
            # entries in RAM are on; the write to the address table is done
            on = {0xe1c: 1 << 30, 0xf70: 1 << 31}.get(a(0) & 0xfff, 0)
            return self.fe.get(a(0), 0) | on
        if name == 'set_frame_engine_data':
            self.fe[a(0)] = a(1)
            self.shrink.append((a(0), a(1)))
            return 0
        if name == '__ECNT_HOOK':
            return 0xffffffff
        if name == 'strlen':
            return len(self.text(a(0)))
        if name in ('strncmp', 'strcmp'):
            n = a(2) if name == 'strncmp' else 256
            x, y = self.text(a(0))[:n], self.text(a(1))[:n]
            return (x > y) - (x < y)
        if name == 'memcmp':
            x, y = (bytes(self.u.mem_read(a(i), a(2))) for i in (0, 1)) if a(2) else (b'', b'')
            return (x > y) - (x < y)
        if name == 'memmove':
            self.u.mem_write(a(0), bytes(self.u.mem_read(a(1), a(2))))
            return a(0)
        if name == 'printk':
            self.said.append(self.text(a(0)).decode('latin1'))
            return 0
        if name == '__printk_ratelimit':
            return 1
        if name in ('panic', '__stack_chk_fail'):
            raise SystemExit('stock calls %s()' % name)
        return super().import_(name)

    def skb(self, frame):
        s, head = self.alloc(512), self.alloc(2048)
        self.u.mem_write(head + 64, frame)
        self.w32(s + 8, self.dev)
        self.w32(s + 84, len(frame))
        self.u.mem_write(s + 158, struct.pack('<H', 64))
        self.u.mem_write(s + 168, struct.pack('<HHB', MAGIC_GE, INDEX | (REASON_BIND & 1) << 15,
                                              REASON_BIND >> 1))
        self.w32(s + 476, head)
        self.w32(s + 480, head + 64)
        return s

    def entry(self, frame, prepared, port):
        self.u.mem_write(self.table, struct.pack('<%dI' % len(prepared), *prepared))
        info = self.alloc(16)
        # as eth.ko does for a socket: bit 15 always, also for a frame with a VLAN tag.
        # Read in its macEN7512STagInsert() and only handed in here
        self.u.mem_write(info, struct.pack('<IHH', 0, 0x8000 | 1 << port, 0))
        self.said.clear()
        self.shrink.clear()
        self.call('PpeTxHandler', self.skb(frame), info, MAGIC_GE)
        w = struct.unpack('<%dI' % (SIZE // 4), self.u.mem_read(self.table, SIZE))
        if w[0] >> 28 & 3 != 2:
            raise SystemExit('stock made no entry: %r' % self.said)
        smac = [v for a, v in self.shrink if a & 0xfff == 0xf74]
        return w, smac[::-1] or [0, 0]


def data_symbols():
    """What the module takes from the kernel and is not called: numbers and hooks."""
    from elftools.elf.elffile import ELFFile
    used, called = set(), set()
    with open(KO, 'rb') as fh:
        elf = ELFFile(fh)
        syms = elf.get_section_by_name('.symtab')
        for sec in elf.iter_sections():
            if sec['sh_type'] == 'SHT_REL':
                for r in sec.iter_relocations():
                    s = syms.get_symbol(r['r_info_sym'])
                    if s['st_shndx'] == 'SHN_UNDEF':
                        (called if r['r_info_type'] in (28, 29) else used).add(s.name)
        own = {s.name for s in syms.iter_symbols()
               if s.name in ('PpeFoeBase', 'foe_ext', 'gPpeFoeSize')}
    if len(own) != 3:
        raise SystemExit('not the hw_nat.ko this was written for')
    return used - called


def fields(w, family):
    f = {'state': w[0] >> 28 & 3, 'udp': w[0] >> 30 & 1, 'type': w[0] >> 25 & 7,
         'ttl': w[0] >> 24 & 1, 'pppoe': w[0] >> 22 & 1, 'vpm': w[0] >> 20 & 3,
         'vlan_layer': w[0] >> 16 & 15}
    ib2, m = (w[4], 11) if family == 4 else (w[11], 12)
    f.update(dscp=ib2 >> 24, port_ag=ib2 >> 13 & 0x7ff, pse_qos=ib2 >> 9 & 1,
             pse_port=ib2 >> 5 & 15, nbq=ib2 & 31, data=w[10],
             vlan1=w[m] & 0xffff, etype=w[m] >> 16, dmac='%08x%04x' % (w[m + 1], w[m + 2] >> 16),
             vlan2=w[m + 2] & 0xffff)
    if family == 4:
        f.update(smac='%08x%04x' % (w[14], w[15] >> 16), sid=w[15] & 0xffff,
                 new='%08x %08x %08x' % w[5:8])
    else:
        f.update(sid=w[15] & 0xffff, smac_index=w[15] >> 16 & 31)
    return f


def run(cases):
    out = []
    for fam in (4, 6):
        for case in cases:
            name, vlans, pppoe, up, port = case
            w, smac = HwNat().entry(packet(fam, vlans, pppoe, up), unbound(fam, up), port)
            out.append(('IPv%d %s' % (fam, name), fam, case, w, smac))
    return out


def header(res):
    o = ['/* Made by tests/hwnat-stock.py, do not edit: the table entries that the',
         " * stock firmware's hw_nat.ko makes for the EN7523 (run in an emulator), 16",
         ' * words each. Stock has entries of 64 bytes, and for IPv6 a table of source',
         ' * addresses beside them: smac_hi and smac_lo. All addresses are made up.',
         ' */',
         'static const struct {',
         '\tconst char *name;',
         '\tbool ipv6, up;',
         '\tu8 port;',
         '\tu16 sid, vlan[2]; /* the outer one first */',
         '\tu32 w[16];',
         '\tu32 smac_hi, smac_lo;',
         '} stock_entries[] = {']
    for name, fam, (_n, vlans, pppoe, up, port), w, smac in res:
        o.append('\t{ "%s", %d, %d, %d, 0x%x, { %s }, {' % (
            name, fam == 6, up, port, SID * pppoe,
            ', '.join('%d' % tci for _tpid, tci in vlans + [(0, 0)] * (2 - len(vlans)))))
        o += ['\t\t' + ' '.join('0x%08x,' % x for x in w[i:i + 4]) for i in range(0, 16, 4)]
        o.append('\t}, 0x%x, 0x%x },' % tuple(smac))
    return '\n'.join(o + ['};', ''])


def main():
    if not os.path.isfile(KO):
        print('stock hw_nat.ko: SKIPPED (no backup here)')
        return 0
    try:
        import elftools         # noqa: F401
        import unicorn          # noqa: F401
    except ImportError as e:
        print('stock hw_nat.ko: SKIPPED (%s)' % e)
        return 0
    if '--show' in sys.argv[1:]:
        for name, fam, _case, w, smac in run(CASES + MORE):
            print('%s:' % name, ' '.join('%s=%s' % (k, v if isinstance(v, str) else '%x' % v)
                                         for k, v in fields(w, fam).items()),
                  'smac_table=%x,%x' % tuple(smac) if fam == 6 else '')
        return 0
    res = run(CASES)
    text = header(res)
    if '--print' in sys.argv[1:]:
        sys.stdout.write(text)
        return 0
    with open(WANT) as fh:
        if fh.read() != text:
            print('FAIL stock hw_nat.ko: the list is not what stock does')
            return 1
    print('stock hw_nat.ko: the list is what stock does (%d entries)' % len(res))
    return 0


if __name__ == '__main__':
    # fibre-stock.py keeps the module's name in a global of its own
    HwNat.__mro__[1].load.__globals__['KO'] = KO
    sys.exit(main())
