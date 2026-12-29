"""What a UBI that reads everything right finds on the made-up chip of vm.py: the
volumes, U-Boot's environment, and the reasons to refuse the flash. In plain Python
and out of the memory file, so nothing there is changed by looking. The router's real
U-Boot (realboot.py) takes much longer, and does not say what is in the volumes."""
import hashlib, zlib

FLASH, BLOCK, PAGE, LEB = 512 << 20, 0x20000, 2048, 126976
STATE, BLOCKS = 2 * FLASH, 2 * FLASH + FLASH // PAGE
BAD = 1000, 2000, 3000                  # simnand.c says so
NOT = bytes(255 - i for i in range(256))
TABLE = 0x7FFFEFFF                      # the volume with the volume table in it


def crc(b):
    return (zlib.crc32(b) ^ 0xFFFFFFFF).to_bytes(4, "big")


def big(b):
    return int.from_bytes(b, "big")


def look(memory):
    """{"volumes": {number: (blocks, name, marked)}, "sums": {name: sum of all of it},
    "why": [reasons for U-Boot to refuse, or for having no environment], "env": {...}}"""
    parts, why, got = {}, [], {}
    with open(memory, "rb") as f:

        def read(at, n):
            f.seek(at)
            return f.read(n)

        for n in range(8, FLASH // BLOCK):
            pages = read(STATE + n * 64, 64)
            if n in BAD or read(BLOCKS + n, 1) == b"\2":
                continue
            first, second = (read(FLASH + n * BLOCK + at, 64).translate(NOT) for at in (0, PAGE))
            if pages[1] == 2 or second[:4] != b"UBI!" or crc(second[:60]) != second[60:]:
                continue
            if pages[0] != 2 and first == b"\xff" * 64:
                continue                # "empty": U-Boot erases it
            parts.setdefault((big(second[8:12]), big(second[12:16])), []).append((big(second[40:48]), n, second, pages))
        for part, found in parts.items():
            found.sort(key=lambda x: x[:2], reverse=True)
            if len(found) > 1 and found[0][0] == found[1][0]:
                why.append(f"blocks {found[0][1]} and {found[1][1]} are both part {part} with number {found[0][0]}")
            for number, n, head, pages in found:
                data = read(FLASH + n * BLOCK + 2 * PAGE, LEB).translate(NOT)
                # a copy that was cut short counts only when there is no older one
                if head[6] and n != found[-1][1] and crc(data[:big(head[20:24])]) != head[32:36]:
                    continue
                got[part] = b"TORN" + data[4:] if 2 in pages[2:] else data
                break
    tables = [t for t in (got.get((TABLE, i)) for i in (0, 1))
              if t and all(crc(t[i * 172:i * 172 + 168]) == t[i * 172 + 168:i * 172 + 172] for i in range(128))]
    if not tables:
        why.append("no volume table")
    volumes = {}
    for i in range(128 if tables else 0):
        r = tables[0][i * 172:i * 172 + 172]
        if big(r[:4]):
            volumes[i] = big(r[:4]), r[16:16 + big(r[14:16])].decode("latin1"), r[13]
    sums = {name: hashlib.sha256(b"".join(got.get((i, n), b"\xff" * LEB) for n in range(size))).hexdigest()[:16]
            for i, (size, name, _) in volumes.items()}
    env, count = None, 0
    for i in 0, 1:
        d = got.get((i, 0), b"")
        if d and zlib.crc32(d[5:]).to_bytes(4, "little") == d[:4] and not (i in volumes and volumes[i][2]):
            # the later counter, and 0 comes after 255
            if env is None or (d[4] > count if {d[4], count} != {0, 255} else d[4] == 0):
                env, count = dict(v.split(b"=", 1) for v in d[5:].split(b"\0\0")[0].split(b"\0") if b"=" in v), d[4]
    if env is None:
        why.append("no environment")
    return {"volumes": volumes, "sums": sums, "why": why, "env": {k.decode(): v.decode("latin1") for k, v in (env or {}).items()}}
