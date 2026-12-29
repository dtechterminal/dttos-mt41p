/* SPDX-License-Identifier: GPL-2.0-only */
/*
 * For tests/phone-vm.sh: a made-up line chip behind the serial wrapper. The
 * parent's transport en75xx_isi_spi.c is compiled with this file in front of it
 * (gcc -include), so that its accesses to the wrapper come here and every other
 * one goes to the registers as always. In the test only, never for the router.
 *
 * What the chip answers is what the driver of the chip and stock's modules
 * expect, no more: mailbox, reset, firmware download, change of the line's mode,
 * hook. It says nothing about the real chip. All commands go to the kernel's log:
 * "test-chip: w <header> <words>" and "test-chip: r <header>".
 *
 * /sys/module/en75xx_isi_spi/parameters/
 *   chip_id     the device ID it gives (0xac: PEF31001, 0x0c: PEF32001)
 *   chip_dead   1: the wrapper works, nobody answers. 2: the wrapper is stuck
 *               3: as 1, but the wire stays low
 *   chip_dies_at  a mode of the line (0 off, 6 calibrates): it does not take the
 *               order for it, and is dead from then on. "Off" counts only once the
 *               line is on
 *   chip_skips  the same, but it goes on answering
 *   chip_hook   1: the handset is lifted
 *   chip_event  an event of the line is sent once, for example 0: too hot
 */
#include <linux/crc32.h>
#include <linux/io.h>
#include <linux/iopoll.h>
#include <linux/module.h>
#include <linux/platform_device.h>

static int chip_id = 0xac, chip_dead, chip_hook, chip_event = -1, chip_dies_at = -1, chip_skips = -1;
module_param(chip_id, int, 0644);
module_param(chip_dead, int, 0644);
module_param(chip_hook, int, 0644);
module_param(chip_event, int, 0644);
module_param(chip_dies_at, int, 0644);
module_param(chip_skips, int, 0644);

static void __iomem *chip_page;
static struct {
	u32 cfg, status, en;		/* the wrapper */
	u8 cmd, reg, msg[4];		/* the message on the wire */
	unsigned int sent, got;
	u32 word;
	u16 regs[128];			/* the chip */
	u32 in[8], out[32];
	unsigned int n_in, out_r, out_w;
	bool wants_fw, runs_fw;
	unsigned int fw_bytes;
	u32 fw_crc;
	u32 kept[64][8];		/* what was written, by its header */
	unsigned int n_kept;
	int opmode, hook;
} chip;

static void chip_say(u32 word)
{
	chip.out[chip.out_w++ % ARRAY_SIZE(chip.out)] = word;
}

static void chip_line_event(int event)
{
	chip_say(0x09002404);			/* event, line, 4 bytes follow */
	chip_say(chip.opmode << 8 | event);
}

static u32 *chip_kept(u32 header)
{
	unsigned int i;

	for (i = 0; i < chip.n_kept; i++)
		if (chip.kept[i][0] == header)
			break;
	if (i == ARRAY_SIZE(chip.kept))
		i--;
	else if (i == chip.n_kept)
		chip.kept[chip.n_kept++][0] = header;
	return chip.kept[i];
}

static void chip_reset(void)
{
	bool spi = (chip.regs[0x20 / 2] & 0xff) == 3;	/* where it boots from */

	chip.out_r = chip.out_w = chip.n_in = chip.n_kept = 0;
	chip.opmode = 0;
	chip.wants_fw = spi;
	chip.runs_fw = false;
	chip.fw_bytes = 0;
	chip.fw_crc = ~0;
	chip.regs[0x24 / 2] = spi ? 0 : 0x10;
	pr_info("test-chip: reset, boots from %s\n", spi ? "SPI" : "ROM");
}

static void chip_command(void)
{
	u32 header = chip.in[0], len = min(chip.n_in - 1, (header & 0xff) / 4), *kept;
	char words[64] = "";
	unsigned int i;

	if (header >> 31) {
		len = (header & 0xff) / 4;
		pr_info("test-chip: r %08x\n", header);
		kept = chip_kept(header & ~BIT(31));
		if ((header & 0x7fffffff) == 0x0600e60c) {	/* who are you */
			kept[1] = 0x100 | (chip_id & 0xff);	/* one line */
			kept[2] = chip.runs_fw ? 0x02010300 : 0x02000000;
		}
		chip_say(header);
		for (i = 1; i <= len && i < 8; i++)
			chip_say(kept[i]);
		return;
	}
	if ((header & 0xfff0ffff) == 0x01000704 && (chip.opmode || chip.in[1] >> 16 & 0xff)) {
		int mode = chip.in[1] >> 16 & 0xff;

		if (mode == chip_dies_at)
			chip_dead = 1;
		if (mode == chip_dies_at || mode == chip_skips) {
			pr_info("test-chip: does not take the order for mode %d, the line is in mode %d\n", mode, chip.opmode);
			return;
		}
	}
	for (i = 1; i <= len; i++)
		snprintf(words + 9 * i - 9, sizeof(words) - 9 * i + 9, " %08x", chip.in[i]);
	pr_info("test-chip: w %08x%s\n", header, words);
	memcpy(chip_kept(header) + 1, &chip.in[1], len * 4);
	if ((header & 0xfff0ffff) == 0x01000704) {		/* the line's mode */
		chip.opmode = chip.in[1] >> 16 & 0xff;
		chip_line_event(5);
		if (chip.opmode == 6) {				/* calibration ends by itself */
			chip.opmode = 0;
			chip_line_event(5);
		}
	}
}

static void chip_written(void)		/* four bytes for one register */
{
	u32 v = chip.msg[0] << 24 | chip.msg[1] << 16 | chip.msg[2] << 8 | chip.msg[3];

	if (chip.reg == 0x14 && chip.wants_fw) {
		__be32 b = cpu_to_be32(v);

		chip.fw_crc = crc32_le(chip.fw_crc, (u8 *)&b, 4);
		chip.fw_bytes += 4;
		return;
	}
	if (chip.reg == 0x14) {
		chip.in[chip.n_in++] = v;
		if (chip.in[0] >> 31 || chip.n_in == 1 + (chip.in[0] & 0xff) / 4 || chip.n_in == 8) {
			chip_command();
			chip.n_in = 0;
		}
		return;
	}
	if (v >> 16 != (v & 0xffff))
		pr_info("test-chip: register %#x written with two values, %08x\n", chip.reg, v);
	chip.regs[chip.reg / 2 % 128] = v & 0xffff;
	if (chip.reg == 0x06 && v & 0x80) {
		chip.regs[0x06 / 2] &= ~0x80;
		chip_reset();
	}
}

static u32 chip_word(void)		/* what a read of chip.reg gives */
{
	u32 v = chip.regs[chip.reg / 2 % 128], n = chip.out_w - chip.out_r;

	switch (chip.reg) {
	case 0x14:
		return n ? chip.out[chip.out_r++ % ARRAY_SIZE(chip.out)] : 0;
	case 0x18:
		v = min(n * 2, 16U) << 8 | 0x40;
		break;
	case 0x24:
		if (chip.wants_fw && chip.fw_bytes) {
			chip.wants_fw = false;
			chip.runs_fw = true;
			chip.regs[0x24 / 2] = v = 0x10;
			pr_info("test-chip: firmware %u bytes crc32 %08x\n", chip.fw_bytes, ~chip.fw_crc);
			chip_say(0x0900e000);		/* it has started */
		}
		break;
	case 0x10:
		if (chip_event >= 0) {
			chip_line_event(chip_event);
			chip_event = -1;
		}
		/* a handset is seen only with voltage on the line */
		if ((chip.opmode == 2 || chip.opmode == 3) && chip.hook != chip_hook) {
			chip.hook = chip_hook;
			chip_line_event(chip.hook ? 10 : 9);
		}
		v = chip.out_w != chip.out_r ? 0x800 : 0;
		break;
	}
	return v << 16 | v;
}

static u32 chip_readl(const volatile void __iomem *p)
{
	if ((((unsigned long)p ^ (unsigned long)chip_page) & PAGE_MASK) || !chip_page)
		return readl(p);
	switch ((unsigned long)p & ~PAGE_MASK) {
	case 0x000: return chip.cfg;
	case 0x008: return chip_dead == 2 ? 0 : chip.status;
	case 0x00c:
		if (chip_dead)
			return chip_dead == 3 ? 0 : 0xff;
		/* the first byte says nothing, then the word */
		if (chip.got == 2)
			chip.word = chip_word();
		return chip.got >= 2 && chip.got < 6 ? chip.word >> (8 * (5 - chip.got)) & 0xff : 0;
	case 0x010: return chip.en;
	}
	return 0;
}

static void chip_writel(u32 v, volatile void __iomem *p)
{
	if ((((unsigned long)p ^ (unsigned long)chip_page) & PAGE_MASK) || !chip_page) {
		writel(v, p);
		return;
	}
	switch ((unsigned long)p & ~PAGE_MASK) {
	case 0x000:				/* a message begins */
		chip.cfg = v;
		chip.sent = chip.got = 0;
		return;
	case 0x004:
		if ((chip.en & 0x19) != 0x19)	/* the wrapper is off */
			return;
		chip.status |= BIT(1);
		if (chip.sent == 0)
			chip.cmd = v;
		else if (chip.sent == 1)
			chip.reg = v;
		else
			chip.msg[(chip.sent - 2) % 4] = v;
		if (++chip.sent == 6 && chip.cmd == 0x7e && !chip_dead)
			chip_written();
		return;
	case 0x008:
		chip.status &= ~v;
		if (v & BIT(0)) {		/* one byte, please */
			chip.got++;
			chip.status |= BIT(2);
		}
		return;
	case 0x010:
		chip.en = v;
		return;
	}
	pr_info("test-chip: the wrapper's register %#lx is not known\n", (unsigned long)p & ~PAGE_MASK);
}

#undef readl
#undef writel
#define readl(p) chip_readl(p)
#define writel(v, p) chip_writel(v, p)
#define devm_platform_ioremap_resource_byname(d, n) (chip_page = devm_platform_ioremap_resource_byname(d, n))
#define devm_platform_ioremap_resource(d, i) (chip_page = devm_platform_ioremap_resource(d, i))
