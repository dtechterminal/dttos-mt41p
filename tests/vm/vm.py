"""The router as a virtual machine, for tests/flash-vm.py: OpenWrt's real programs
and the real UBI and UBIFS drivers, on a NAND chip made of memory (simnand.c).

The memory is a file, so the chip and the kernel log in pstore stay over a
restart. U-Boot and stock are played by a kernel whose UBI is as Linux has it,
with uboot-init as its first program. real() starts the router's own U-Boot on
the same flash, out of a copy of its partition (realboot.py). The environment has
U-Boot's own scripts and made-up addresses."""
import importlib.util, json, os, pathlib, re, shutil, socket, struct, subprocess, sys, tarfile, tempfile, io, threading, time, zlib
import model

# SLOW=3: all waiting takes that much longer, for a PC that has other work
SLOW = float(os.environ.get("SLOW", 1))

HERE = pathlib.Path(__file__).resolve().parent
TOP = HERE.parent.parent
# the address of the image, and its network
LAN = re.search(r'^CONFIG_TARGET_PREINIT_IP="(.*)"$', (TOP / "device/diffconfig").read_text(), re.M)[1]
NET = LAN.rpartition(".")[0]
MEM, FLASH, LOG = 1088 << 20, 512 << 20, 0x1FF80000  # places in the memory file
BLOCK, PAGE, LEB = 0x20000, 2048, 126976
NOT = bytes(255 - i for i in range(256))
# what stock has, by number (notes/board-facts.md)
VOLUMES = [("env1", 1), ("env2", 1), ("boot1", 29), ("boot2", 29), ("rootfs1", 172), ("rootfs2", 183),
           ("overlay1", 166), ("overlay2", 166), ("art", 13), ("boarddata", 34), ("lastlog", 25)]


# in all our images nobody can write the partition, only UBI gets past that
RO = "simnand.ro=1 "


def sh(*cmd, **kw):
    return subprocess.run([str(c) for c in cmd], check=True, stdout=subprocess.DEVNULL, **kw)


def environment(uboot, flags):
    """U-Boot's own environment, out of a copy of its partition"""
    spec = importlib.util.spec_from_file_location("uboot", TOP / "tests/uboot-start.py")
    start = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(start)
    code, at = start.unpack(uboot.read_bytes())
    env = dict(v.split(b"=", 1) for v in bytes(code[at:code.index(b"\0\0", at)]).split(b"\0"))
    # the two that the router's saved one has and the built-in one has not, or otherwise
    env.update({b"netmode": b"layer3", b"boardid": b"en7523-sutlej-mt41p"})
    env.update({b"ethaddr": b"02:00:00:00:00:01", b"active_image": b"%d" % flags[0],
                b"new_image": b"%d" % flags[1], b"boot_try": b"%d" % flags[2]})
    data = b"\0".join(k + b"=" + v for k, v in env.items()).ljust(0x1F000 - 5, b"\0")
    return zlib.crc32(data).to_bytes(4, "little") + b"\1" + data


class Tools:
    """What every machine needs, made once in <work>"""

    def __init__(self, work, rootfs, itb, fwtool, printenv, zimage, qemu, uboot):
        self.work, self.itb, self.zimage, self.qemu, self.uboot = work, itb, zimage, qemu, uboot
        # tests/vm/kernel.sh puts it beside the other one
        self.plain = pathlib.Path(f"{zimage}.plain")
        # Not named after the process: two runs in two containers can have the same
        # number, and would write into each other's flash
        self.shm = pathlib.Path(tempfile.mkdtemp(prefix="mt41p-vm-", dir="/dev/shm"))
        self.key = work / "key"
        if not self.key.exists():
            sh("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "test", "-f", self.key)
        base = work / "base"
        if base.exists():
            sh("chmod", "-R", "u+rwX", base)
            shutil.rmtree(base)
        subprocess.run(["unsquashfs", "-q", "-n", "-no-xattrs", "-ignore-errors", "-d", str(base), str(rootfs)],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        sh("cp", "-r", f"{TOP}/device/files/.", base)
        if printenv:
            shutil.copy(printenv, base / "usr/sbin/fw_printenv")
            (base / "usr/sbin/fw_setenv").unlink(missing_ok=True)
            (base / "usr/sbin/fw_setenv").symlink_to("fw_printenv")
        shutil.copy(HERE / "00_vm", base / "lib/preinit/")
        shutil.copy(HERE / "job.init", base / "etc/init.d/vm")
        for link, script in (("S99vm", "vm"), ("K89boot-guard", "boot-guard")):
            (base / "etc/rc.d" / link).unlink(missing_ok=True)
            (base / "etc/rc.d" / link).symlink_to(f"../init.d/{script}")
        (base / "etc/dropbear").mkdir(exist_ok=True)
        shutil.copy(f"{self.key}.pub", base / "etc/dropbear/authorized_keys")
        os.chmod(base / "etc/dropbear", 0o700)
        os.chmod(base / "etc/dropbear/authorized_keys", 0o600)
        # the same rules, sooner
        guard = base / "sbin/boot-guard"
        text = guard.read_text()
        for a, b in ("LIMIT:-600", "LIMIT:-200"), ("SETTLE:-60", "SETTLE:-10"), ("STEP:-10", "STEP:-2"):
            assert a in text
            text = text.replace(a, b)
        guard.write_text(text)
        (base / "vm").mkdir(exist_ok=True)
        shutil.copy(HERE / "uboot-init", base / "vm/")
        os.chmod(base / "vm/uboot-init", 0o755)
        box = (TOP / "tests/bank-model-box.sh").read_text()
        (base / "vm/uboot-script").write_text(box[box.index("# --- U-Boot, with"):box.index("# --- one start after")])
        self.root, self.kernel = {}, {}
        # notools: an image without the programs for the boot flags, as today's.
        # nolib: one without the file that boot-guard reads in, too
        for name in ("old", "new", "stock", "notools", "nolib"):
            if name == "notools":
                (base / "usr/sbin/fw_setenv").unlink()
                (base / "usr/sbin/fw_printenv").unlink()
            if name == "nolib":
                (base / "lib/upgrade/mt41p-bank.sh").unlink()
            (base / "vm/version").write_text(name + "\n")
            out = work / f"{name}.squashfs"
            out.unlink(missing_ok=True)
            sh("mksquashfs", base, out, "-comp", "xz", "-b", "256K", "-noappend", "-all-root", "-quiet", "-no-progress")
            os.truncate(out, (out.stat().st_size + 0xFFFF) // 0x10000 * 0x10000 + 0x1000)
            self.root[name] = out
            kernel = work / f"{name}.itb"
            kernel.write_bytes(itb.read_bytes() + name.encode())
            self.kernel[name] = kernel
        self.upgrade, self.back = self.image(fwtool, "new"), self.image(fwtool, "old")
        # the board: QEMU's own device tree, and our name and log memory in it
        self.dtb = work / "virt.dtb"
        subprocess.run([*self.machine(work / "none", dump=f",dumpdtb={self.dtb}")], check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        (work / "none").unlink(missing_ok=True)
        log = "/reserved-memory/ramoops@5ff80000"
        sh("fdtput", "-c", self.dtb, "/reserved-memory", log)
        sh("fdtput", "-t", "s", self.dtb, "/", "compatible", "gxgroup,mt41p", "linux,dummy-virt")
        sh("fdtput", "-t", "s", self.dtb, "/", "model", "GX Group MT41P (virtual)")
        for name, *cells in (("#address-cells", 2), ("#size-cells", 2)):
            sh("fdtput", "-t", "i", self.dtb, "/reserved-memory", name, *cells)
        for node, name in (("/reserved-memory", "ranges"), (log, "no-map")):
            sh("fdtput", "-t", "bx", self.dtb, node, name)
        sh("fdtput", "-t", "s", self.dtb, log, "compatible", "ramoops")
        for name, *cells in (("reg", 0, "5ff80000", 0, "80000"), ("record-size", "20000"), ("console-size", "20000"),
                             ("pmsg-size", "1000"), ("ecc-size", "10")):
            sh("fdtput", "-t", "x", self.dtb, log, name, *cells)
        # what the image says about its flash partition. A second one says that
        # nothing may be written
        tree = work / "image.dtb"
        with open(tree, "wb") as f:
            node = subprocess.run(["fdtget", itb, "/configurations/en7523-sutlej-mt41p", "fdt"], check=True, stdout=subprocess.PIPE, text=True).stdout.strip()
            f.write(subprocess.run(["fdtget", "-t", "r", itb, f"/images/{node}", "data"], check=True, stdout=subprocess.PIPE).stdout[:-1])
        sh("fdtput", "-c", self.dtb, "/mt41p-ubi")
        self.words = {}
        for name in "dttos,ubi-whole", "dttos,ubi-writes":
            said = subprocess.run(["fdtget", tree, "/spi@1fa10000/nand@0/partitions/partition@100000", name], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
            if said.returncode == 0:
                self.words[name] = said.stdout.split()
                sh("fdtput", "-t", "s", self.dtb, "/mt41p-ubi", name, *self.words[name])
        self.dtb_ro = work / "readonly.dtb"
        shutil.copy(self.dtb, self.dtb_ro)
        if "dttos,ubi-writes" in self.words:
            sh("fdtput", "-d", self.dtb_ro, "/mt41p-ubi", "dttos,ubi-writes")
        # and one that nobody has built: it may write bank 2, too (notes/way-back.md)
        self.dtb_back = work / "back.dtb"
        shutil.copy(self.dtb, self.dtb_back)
        sh("fdtput", "-t", "s", self.dtb_back, "/mt41p-ubi", "dttos,ubi-writes", *self.words.get("dttos,ubi-writes", []), "boot2", "rootfs2")
        # U-Boot leaves that memory alone
        self.dtb_uboot = work / "uboot.dtb"
        shutil.copy(self.dtb, self.dtb_uboot)
        sh("fdtput", "-t", "s", self.dtb_uboot, log, "compatible", "none")

    def image(self, fwtool, name):
        out = self.work / f"{name}.bin"
        with tarfile.open(out, "w", format=tarfile.USTAR_FORMAT) as tar:
            folder = tarfile.TarInfo("sysupgrade-gxgroup_mt41p")
            folder.type, folder.mode = tarfile.DIRTYPE, 0o755
            tar.addfile(folder)
            for file, data in (("CONTROL", b"BOARD=gxgroup_mt41p\n"), ("kernel", self.kernel[name].read_bytes()),
                               ("root", self.root[name].read_bytes())):
                info = tarfile.TarInfo(f"sysupgrade-gxgroup_mt41p/{file}")
                info.size = len(data)
                tar.addfile(info, io.BytesIO(data))
        meta = self.work / "meta.json"
        meta.write_text('{ "metadata_version": "1.1", "compat_version": "1.0", "supported_devices":["gxgroup,mt41p"], '
                        '"version": { "dist": "OpenWrt", "version": "SNAPSHOT", "revision": "x", "target": "airoha/en7523", "board": "gxgroup_mt41p" } }')
        sh(fwtool, "-I", meta, out)
        return out

    def machine(self, memory, dump=""):
        return [str(self.qemu), "-M", f"virt,memory-backend=m,highmem=off{dump}", "-cpu", "cortex-a7", "-m", str(MEM >> 20),
                "-object", f"memory-backend-file,id=m,size={MEM},mem-path={memory},share=on",
                "-display", "none", "-monitor", "none", "-serial", "stdio", "-no-reboot", "-nodefaults"]


class Router:
    def __init__(self, tools, name, flags=(1, 1, 1), verbose=False, bank1="old"):
        self.t, self.name, self.verbose = tools, name, verbose
        self.memory = tools.shm / name
        self.logfile = open(tools.work / f"{name}.log", "w")
        self.proc = None
        work = tools.work / f"make-{name}"
        work.mkdir(exist_ok=True)
        env = work / "env"
        env.write_bytes(environment(tools.uboot, flags))
        files = {"env1": env, "env2": env, "boot1": tools.kernel[bank1], "rootfs1": tools.root[bank1],
                 "boot2": tools.kernel["stock"], "rootfs2": tools.root["stock"]}
        # stock's own file systems: whoever mounts one for writing changes it
        (work / "dir").mkdir()
        (work / "dir/file").write_text("stock's own")
        for vol, lebs in VOLUMES:
            if vol in ("overlay1", "overlay2", "lastlog"):
                files[vol] = work / vol
                sh("mkfs.ubifs", "-m", "2048", "-e", LEB, "-c", lebs, "-x", "none", "-F", "-d", work / "dir", "-o", files[vol])
        ini = []
        for i, (vol, lebs) in enumerate(VOLUMES):
            if vol not in files:
                files[vol] = work / vol
                files[vol].write_bytes(vol.encode() * 1000)
            ini.append(f"[{vol}]\nmode=ubi\nimage={files[vol]}\nvol_id={i}\nvol_size={lebs * LEB}\nvol_type=dynamic\nvol_name={vol}\n")
        (work / "ini").write_text("\n".join(ini))
        sh("ubinize", "-p", "128KiB", "-m", "2048", "-s", "2048", "-o", work / "ubi", work / "ini")
        data = (work / "ubi").read_bytes()
        with open(self.memory, "wb") as f:
            f.truncate(MEM)
            f.seek(FLASH + 0x100000)
            f.write(data.translate(NOT))
            f.seek(2 * FLASH + 0x100000 // PAGE)
            f.write(bytes(data[i:i + PAGE] != b"\xff" * PAGE for i in range(0, len(data), PAGE)))
            # the free blocks have been used by UBI before, as all of the router's
            for at in range(0x100000 + len(data), FLASH, BLOCK):
                f.seek(FLASH + at)
                f.write(data[:PAGE].translate(NOT))
                f.seek(2 * FLASH + at // PAGE)
                f.write(b"\1")
        shutil.rmtree(work)
        self.ports()

    def close(self):
        self.stop()
        self.memory.unlink(missing_ok=True)

    def copy(self, name):
        """another router with the same flash"""
        twin = object.__new__(Router)
        twin.__dict__.update(self.__dict__, name=name, memory=self.t.shm / name,
                             logfile=open(self.t.work / f"{name}.log", "w"), proc=None)
        sh("cp", "--sparse=always", self.memory, twin.memory)
        twin.ports()
        return twin

    def ports(self):
        """two free ports of this PC for the router's web page and SSH"""
        with socket.socket() as s, socket.socket() as s2:
            s.bind(("127.0.0.1", 0)), s2.bind(("127.0.0.1", 0))
            self.web, self.ssh = s.getsockname()[1], s2.getsockname()[1]

    def stop(self):
        if self.proc and self.proc.poll() is None:
            self.proc.kill()
            self.proc.wait()

    def power_off(self):
        """pulls the plug: the kernel log in memory is gone, too"""
        self.stop()
        with open(self.memory, "r+b") as f:
            f.seek(LOG)
            f.write(b"\0" * 0x80000)

    def blocks(self, vol):
        """where a volume lies: the number of each block on the chip, by the second header"""
        found = []
        with open(self.memory, "rb") as f:
            for n in range(8, FLASH // BLOCK):
                f.seek(FLASH + n * BLOCK + PAGE)
                head = f.read(16).translate(NOT)
                if head[:4] == b"UBI!" and int.from_bytes(head[8:12], "big") == vol:
                    found.append(n)
        return found

    def block(self, vol, lnum):
        """the block on the chip that holds part <lnum> of a volume"""
        with open(self.memory, "rb") as f:
            for n in self.blocks(vol):
                f.seek(FLASH + n * BLOCK + PAGE + 12)
                if int.from_bytes(f.read(4).translate(NOT), "big") == lnum:
                    return n

    def lose(self, vol, lnum):
        """UBI has erased this block, and written its first page again"""
        n = self.block(vol, lnum)
        with open(self.memory, "r+b") as f:
            f.seek(FLASH + n * BLOCK + PAGE)
            f.write(bytes(BLOCK - PAGE))
            f.seek(2 * FLASH + n * 64 + 1)
            f.write(bytes(63))

    def flip(self, vol, at):
        """one bit is wrong there, and the flash does not know"""
        n = self.block(vol, at // LEB)
        with open(self.memory, "r+b") as f:
            f.seek(FLASH + n * BLOCK + 2 * PAGE + at % LEB)
            b = f.read(1)[0]
            f.seek(-1, 1)
            f.write(bytes([b ^ 1]))

    def worn(self, block, count):
        """says that this block was erased so many times"""
        with open(self.memory, "r+b") as f:
            f.seek(FLASH + block * BLOCK)
            head = f.read(60).translate(NOT)
            head = head[:8] + count.to_bytes(8, "big") + head[16:]
            f.seek(FLASH + block * BLOCK)
            f.write((head + (zlib.crc32(head) ^ 0xFFFFFFFF).to_bytes(4, "big")).translate(NOT))

    def headers(self):
        """{block of the chip: (volume, part, sequence number)}, by the second headers"""
        found = {}
        with open(self.memory, "rb") as f:
            for n in range(8, FLASH // BLOCK):
                f.seek(FLASH + n * BLOCK + PAGE)
                head = f.read(64).translate(NOT)
                if head[:4] == b"UBI!":
                    found[n] = tuple(int.from_bytes(head[a:b], "big") for a, b in ((8, 12), (12, 16), (40, 48)))
        return found

    def raw(self, blocks):
        """a sum of all that is in these blocks, and whether a page was written or torn"""
        sums = {}
        with open(self.memory, "rb") as f:
            for n in blocks:
                f.seek(FLASH + n * BLOCK)
                data = f.read(BLOCK)
                f.seek(2 * FLASH + n * 64)
                sums[n] = zlib.crc32(data + f.read(64))
        return sums

    def real(self, cut=0, fault=""):
        """one start of the router's real U-Boot on this flash. fault: a page it reads
        wrong, see realboot.py"""
        p = subprocess.run([sys.executable, "-B", str(HERE / "realboot.py"), str(self.t.uboot), str(self.memory), str(cut), fault],
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        if p.returncode:
            raise RuntimeError(p.stderr[-800:])
        return json.loads(p.stdout)

    def start(self, *a, **kw):
        # A port can be somebody else's by now, or have been one end of a knock() a minute
        # ago. QEMU then ends at once, and the router would seem to have said nothing.
        for _ in range(20):
            self.power_on(*a, **kw)
            while not self.log and self.proc.poll() is None:
                time.sleep(0.02)
            if self.proc.poll() is not None:
                self.reader.join()
            if not any("host forwarding rule" in line for line in self.log):
                return
            self.proc.wait()
            self.ports()
        raise RuntimeError(f"{self.name}: no free port: {self.log}")

    def power_on(self, args, job="", disk=None, uboot=False, tree=None):
        jobfile = self.t.work / f"{self.name}.job"
        assert len(job) < 0x10000
        jobfile.write_text(job + "\n")
        os.truncate(jobfile, 0x10000)
        disks = []
        # QEMU's virt board numbers them from behind
        for i, file in reversed(list(enumerate([self.t.root["old"], jobfile, disk or self.t.upgrade]))):
            disks += ["-drive", f"file={file},format=raw,if=none,id=d{i},readonly=on", "-device", f"virtio-blk-device,drive=d{i}"]
        net = ["-netdev", "user,id=n0,restrict=on", "-device", "virtio-net-device,netdev=n0,mac=02:00:00:00:00:03",
               "-netdev", f"user,id=n1,net={NET}.0/24,host={NET}.2,dns={NET}.3,restrict=on,"
               f"hostfwd=tcp:127.0.0.1:{self.web}-{LAN}:80,hostfwd=tcp:127.0.0.1:{self.ssh}-{LAN}:22",
               "-device", "virtio-net-device,netdev=n1,mac=02:00:00:00:00:02"]
        kernel, dtb = (self.t.plain, self.t.dtb_uboot) if uboot else (self.t.zimage, tree or self.t.dtb)
        cmd = [*self.t.machine(self.memory), "-kernel", str(kernel), "-dtb", str(dtb), *disks, *net, "-append",
               f"console=ttyAMA0 mem=512M panic=1 simnand.phys=0x60000000 ubi.mtd=ubi rootfstype=squashfs {args}"]
        self.log = []
        self.proc = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        self.reader = threading.Thread(target=self.read, args=(self.proc, self.log), daemon=True)
        self.reader.start()

    def read(self, proc, log):
        t0 = time.time()
        for line in proc.stdout:
            line = line.decode("latin1").rstrip()
            log.append(line)
            self.logfile.write(f"{time.time() - t0:6.1f} {line}\n")
            self.logfile.flush()
            if self.verbose:
                print(f"{self.name}: {line}", flush=True)

    def wait(self, pattern=None, limit=400, client=True):
        """until a line matches, or the router restarts; plays the PC on the LAN"""
        t0, seen, limit = time.time(), 0, limit * SLOW
        next_try = 0
        while time.time() - t0 < limit:
            ended = self.proc.poll() is not None
            if ended:
                self.reader.join()
            log = self.log[seen:]
            seen += len(log)
            for line in log:
                if pattern and re.search(pattern, line):
                    return line
            if ended:
                return None
            if client and time.time() > next_try:
                next_try = time.time() + 3
                threading.Thread(target=self.knock, daemon=True).start()
            time.sleep(0.2)
        raise TimeoutError(f"{self.name}: no '{pattern}' in {limit} s, last lines:\n" + "\n".join(self.log[-15:]))

    def knock(self):
        try:
            with socket.create_connection(("127.0.0.1", self.web), 2) as s:
                s.settimeout(2)
                s.sendall(b"HEAD / HTTP/1.0\r\n\r\n")
                s.recv(100)
        except OSError:
            pass

    def uboot(self, look=False, job="", disk=None):
        """one start of U-Boot: the bank it picks, 0 when only asked to look"""
        self.start("root=/dev/vda init=/vm/uboot-init" + (" vm=look" if look or job else "") + (" vm=job" if job else ""), job, disk, uboot=True)
        self.wait(None, 120, client=False)
        text = "\n".join(self.log)
        assert "VM bank" in text and "VM BUG" not in text, "\n".join(self.log[-20:])
        self.volumes = {m[2]: (int(m[1]), int(m[3]), m[4]) for m in re.finditer(r"VM volume (\d+) (\S+) (\d+) (\w+)", text)}
        self.marked = [int(n) for n in re.findall(r"VM marked (\d+)", text)]
        self.flags = re.search(r"VM flags (\S+)", text)[1]
        self.mark = re.search(r"VM flags \S+ ?(.*)", text)[1]
        return re.search(r"VM bank (\w+)", text)[1]

    def openwrt(self, bank=1, job="", more="", disk=None, ro=False, back=False):
        """OpenWrt, or for bank 2 the same programs as stock. With ro the image is one
        that may write nothing, with back one that may write bank 2, too"""
        root = {1: 4, 2: 5}[bank]
        self.start(f"ubi.block=0,rootfs{bank} root=/dev/ubiblock0_{root} ethaddr=020000000001 {RO if bank == 1 else ''}{more}",
                   job, disk, uboot=bank == 2, tree=self.t.dtb_ro if ro else self.t.dtb_back if back else None)
