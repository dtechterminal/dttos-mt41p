// SPDX-License-Identifier: GPL-2.0-only
/*
 * A NAND chip made of memory, for tests in QEMU: the geometry of the MT41P's
 * flash. The memory lies above "mem=" and is a file on the host, so it stays
 * over a restart. It can cut the power in the middle of a write.
 *
 * phys + 0          the data, SIZE bytes, with every bit turned over, so that an
 *                   erased chip is an empty file
 * phys + SIZE       one byte per page: 0 erased, 1 written, 2 torn
 * after that        one byte per block: 0 good, 1 worn out, 2 marked bad
 */
#include <linux/delay.h>
#include <linux/init.h>
#include <linux/io.h>
#include <linux/module.h>
#include <linux/mtd/mtd.h>
#include <linux/mtd/partitions.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/random.h>
#include <linux/reboot.h>

#define SIZE	0x20000000UL
#define BLOCK	0x20000UL
#define PAGE	2048UL

static unsigned long phys;
module_param(phys, ulong, 0444);
static bool ro;			/* the "ubi" partition is read-only */
module_param(ro, bool, 0444);
static unsigned int ops;	/* erases and page writes so far */
module_param(ops, uint, 0444);
static unsigned int cut;	/* lose power in the middle of this many more */
module_param(cut, uint, 0644);
static unsigned int fail;	/* from this many more on, every write fails */
module_param(fail, uint, 0644);
static bool wrong;		/* one bit of every page goes wrong, and nobody is told */
module_param(wrong, bool, 0644);
static unsigned int tear;	/* this many page writes from now one cannot be read back */
module_param(tear, uint, 0644);
static unsigned int wear;	/* this many page writes from now the block wears out */
module_param(wear, uint, 0644);
static unsigned int flip;	/* every n-th read has had to correct bits */
module_param(flip, uint, 0644);
static unsigned int hang;	/* from this many page writes on the chip never answers */
module_param(hang, uint, 0644);
static unsigned int reads;	/* pages read so far */
module_param(reads, uint, 0644);

/*
 * What is in the flash is all right, and it is read wrong:
 *
 * rules=<kind>:<block>:<last block>:<page>:<last page>:<skip>:<count>[;...]
 *   These pages of these blocks of the chip, after <skip> reads of one, <count>
 *   times, 0 for good
 * rnd=<seed>:<one read in so many>:<kinds, a bit for each>:<how many in all>
 *   Anywhere on the chip
 */
enum { KIND_NONE, KIND_EMPTY, KIND_NONSENSE_ECC, KIND_PAGE_BEFORE, KIND_EMPTY_FLIPS,
	KIND_FLIPS, KIND_ZEROS, KIND_ONE_BIT, KIND_NO_ANSWER, KIND_NEXT_BLOCK,
	KIND_ECC, KIND_NONSENSE, KIND_EMPTY_ECC, KIND_TIMEOUT, KINDS };

struct rule {
	int kind;
	unsigned long from, to, p1, p2, skip, count;
	bool off;
};
static struct rule rules[16];
static int nrules;
static char rules_text[900];
static unsigned int hits;	/* pages read wrong so far */
module_param(hits, uint, 0444);
static unsigned int seed;
static unsigned long rate, kinds, left;

static int rules_set(const char *val, const struct kernel_param *kp)
{
	const char *s = val;
	int n = 0;

	nrules = 0;
	strscpy(rules_text, val);
	while (*s && *s != '\n' && n < ARRAY_SIZE(rules)) {
		struct rule r = {};

		if (sscanf(s, "%d:%lu:%lu:%lu:%lu:%lu:%lu", &r.kind, &r.from, &r.to, &r.p1, &r.p2, &r.skip, &r.count) != 7)
			return -EINVAL;
		rules[n++] = r;
		s += strcspn(s, ";");
		s += *s == ';';
	}
	nrules = n;
	return 0;
}

static int rules_get(char *b, const struct kernel_param *kp)
{
	return sprintf(b, "%s\n", rules_text);
}

static const struct kernel_param_ops rules_ops = { .set = rules_set, .get = rules_get };
module_param_cb(rules, &rules_ops, NULL, 0644);

static int rnd_set(const char *val, const struct kernel_param *kp)
{
	return sscanf(val, "%u:%lu:%lu:%lu", &seed, &rate, &kinds, &left) == 4 && rate ? 0 : -EINVAL;
}

static const struct kernel_param_ops rnd_ops = { .set = rnd_set };
module_param_cb(rnd, &rnd_ops, NULL, 0200);

static unsigned int calls;	/* reads, for flip */

static DEFINE_MUTEX(lock);

static void copy(u8 *to, const u8 *from, unsigned long len)
{
	while (len--)
		*to++ = ~*from++;
}

static u8 *map(unsigned long at, unsigned long len)
{
	return memremap(phys + at, len, MEMREMAP_WB);
}

/* the state of a block: read it, and set it when <set> is not 0 */
static u8 block(unsigned long at, u8 set)
{
	u8 *p = map(SIZE + SIZE / PAGE + at / BLOCK, 1), old = *p;

	if (set)
		*p = set;
	memunmap(p);
	return old;
}

static bool power_cut(void)
{
	ops++;
	return cut && --cut == 0;
}

static bool broken(void)
{
	if (fail > 1) {
		fail--;
		return false;
	}
	return fail == 1;
}

static void __noreturn off(void)
{
	pr_emerg("simnand: POWER CUT\n");
	local_irq_disable();
	emergency_restart();
	for (;;)
		;
}

static u32 next_rnd(void)
{
	seed ^= seed << 13;
	seed ^= seed >> 17;
	seed ^= seed << 5;
	return seed;
}

/* is this page read wrong this time, and how? */
static int fault(unsigned long n, unsigned long page)
{
	int i, k;

	for (i = 0; i < nrules; i++) {
		struct rule *r = &rules[i];

		if (r->off || n < r->from || n > r->to || page < r->p1 || page > r->p2)
			continue;
		if (r->skip) {
			r->skip--;
			continue;
		}
		if (r->count && --r->count == 0)
			r->off = true;
		hits++;
		return r->kind;
	}
	if (!seed || !left || next_rnd() % rate)
		return KIND_NONE;
	do
		k = next_rnd() % KINDS;
	while (!(kinds >> k & 1));
	left--;
	hits++;
	pr_info("simnand: page %lu of block %lu is read wrong, kind %d\n", page, n, k);
	return k;
}

/* Spoils <n> bytes read at <off> of a page. Returns what a driver would say */
static int spoil(int kind, u8 *buf, unsigned long n, unsigned long off,
		 unsigned long start, unsigned long page)
{
	static unsigned long before;	/* where the page read last begins */
	unsigned long at = start + page * PAGE, other = 0;
	u8 *p;

	switch (kind) {
	case KIND_EMPTY:
	case KIND_EMPTY_FLIPS:
	case KIND_EMPTY_ECC:
		memset(buf, 0xff, n);
		break;
	case KIND_NONSENSE_ECC:
		memset(buf, 0x5a, n);
		break;
	case KIND_ZEROS:
		memset(buf, 0, n);
		break;
	case KIND_ONE_BIT:
		buf[n / 2] ^= 4;
		break;
	case KIND_NONSENSE:
		get_random_bytes(buf, n);
		break;
	case KIND_PAGE_BEFORE:
		other = before;
		break;
	case KIND_NEXT_BLOCK:
		other = at + BLOCK < SIZE ? at + BLOCK : 0;
		break;
	}
	if (other) {
		p = map(other, PAGE);
		copy(buf, p + off, n);
		memunmap(p);
	}
	before = at;
	switch (kind) {
	case KIND_NONSENSE_ECC:
	case KIND_ECC:
	case KIND_EMPTY_ECC:
		return -EBADMSG;
	case KIND_EMPTY_FLIPS:
	case KIND_FLIPS:
		return -EUCLEAN;
	case KIND_NO_ANSWER:
		return -EIO;
	case KIND_TIMEOUT:
		return -ETIMEDOUT;
	}
	return 0;
}

static int sim_erase(struct mtd_info *mtd, struct erase_info *ei)
{
	unsigned long at = ei->addr;
	u8 *p, *s;

	mutex_lock(&lock);
	for (; at < ei->addr + ei->len; at += BLOCK) {
		if (broken() || block(at, 0)) {
			mutex_unlock(&lock);
			ei->fail_addr = at;
			return -EIO;
		}
		p = map(at, BLOCK);
		s = map(SIZE + at / PAGE, BLOCK / PAGE);
		if (power_cut()) {
			memset(p, 0, BLOCK / 2);
			memset(s, 0, BLOCK / PAGE / 2);
			memset(s + BLOCK / PAGE / 2, 2, BLOCK / PAGE / 2);
			off();
		}
		memset(p, 0, BLOCK);
		memset(s, 0, BLOCK / PAGE);
		memunmap(p);
		memunmap(s);
	}
	mutex_unlock(&lock);
	return 0;
}

static int sim_read(struct mtd_info *mtd, loff_t from, size_t len,
		    size_t *retlen, u_char *buf)
{
	unsigned long at = from, end = at + len, page;
	int ret = 0;

	mutex_lock(&lock);
	while (at < end) {
		unsigned long start = at & ~(BLOCK - 1);
		unsigned long n = min(end, start + BLOCK) - at;
		u8 *p = map(start, BLOCK), *s = map(SIZE + start / PAGE, BLOCK / PAGE);

		copy(buf, p + at - start, n);
		for (page = (at - start) / PAGE; page * PAGE < at - start + n; page++) {
			reads++;
			if (s[page] == 2)
				ret = -EBADMSG;
			if (nrules || seed) {
				unsigned long a = max(start + page * PAGE, at), b = min(start + (page + 1) * PAGE, at + n);
				int e = spoil(fault(start / BLOCK, page), buf + a - at, b - a, a % PAGE, start, page);

				/* the worst of them counts */
				if (e && ret != -EIO && !(ret == -EBADMSG && e == -EUCLEAN))
					ret = e;
			}
		}
		memunmap(p);
		memunmap(s);
		buf += n;
		at += n;
	}
	if (!ret && flip && ++calls % flip == 0)
		ret = -EUCLEAN;
	/* as a driver does it: /sys/class/mtd/mtd1/ecc_failures and corrected_bits */
	if (ret == -EBADMSG)
		mtd->ecc_stats.failed++;
	if (ret == -EUCLEAN)
		mtd->ecc_stats.corrected++;
	mutex_unlock(&lock);
	*retlen = len;
	return ret;
}

static int sim_write(struct mtd_info *mtd, loff_t to, size_t len,
		     size_t *retlen, const u_char *buf)
{
	unsigned long at = to, end = at + len;
	int ret = 0;

	*retlen = 0;
	if ((at | len) & (PAGE - 1))
		return -EINVAL;
	mutex_lock(&lock);
	for (; at < end && !ret; at += PAGE, buf += PAGE) {
		u8 *p, *s;

		if (hang && --hang == 0) {
			pr_emerg("simnand: HANGS\n");
			for (;;)	/* with the lock: reads hang, too */
				msleep(1000);
		}
		if (wear && --wear == 0)
			block(at, 1);
		if (broken() || block(at, 0)) {
			ret = -EIO;
			break;
		}
		p = map(at, PAGE);
		s = map(SIZE + at / PAGE, 1);
		if (*s) {
			pr_emerg("simnand: page %lu written twice\n", at / PAGE);
			ret = -EIO;
		} else if (power_cut()) {
			copy(p, buf, PAGE / 2);
			*s = 2;
			off();
		} else {
			copy(p, buf, PAGE);
			if (wrong)
				p[100] ^= 1;
			*s = tear && --tear == 0 ? 2 : 1;
			*retlen += PAGE;
		}
		memunmap(p);
		memunmap(s);
	}
	mutex_unlock(&lock);
	return ret;
}

static int sim_isbad(struct mtd_info *mtd, loff_t ofs)
{
	unsigned long b = (unsigned long)ofs / BLOCK;

	return b == 1000 || b == 2000 || b == 3000 || block(ofs, 0) == 2;
}

static int sim_markbad(struct mtd_info *mtd, loff_t ofs)
{
	pr_emerg("simnand: block %lu marked bad\n", (unsigned long)ofs / BLOCK);
	block(ofs, 2);
	return 0;
}

static struct mtd_info chip = {
	.name = "spi_nand",
	.type = MTD_NANDFLASH,
	.flags = MTD_CAP_NANDFLASH,
	.size = SIZE,
	.erasesize = BLOCK,
	.writesize = PAGE,
	.writebufsize = PAGE,
	.oobsize = 128,
	.owner = THIS_MODULE,
	._erase = sim_erase,
	._read = sim_read,
	._write = sim_write,
	._block_isbad = sim_isbad,
	._block_markbad = sim_markbad,
};

static struct mtd_partition parts[] = {
	{ .name = "u-boot", .size = 0x100000, .mask_flags = MTD_WRITEABLE },
	{ .name = "ubi", .offset = 0x100000, .size = MTDPART_SIZ_FULL },
};

/* how much was written, for tests that want to cut the power in between */
static int sim_reboot(struct notifier_block *nb, unsigned long code, void *cmd)
{
	pr_emerg("simnand: %u writes and erases, %u pages read\n", ops, reads);
	return NOTIFY_DONE;
}

static struct notifier_block sim_notifier = {
	.notifier_call = sim_reboot,
	.priority = -255,
};

static int __init sim_init(void)
{
	register_reboot_notifier(&sim_notifier);
	if (!phys)
		return 0;
	if (ro)
		parts[1].mask_flags = MTD_WRITEABLE;
	/* what the image's device tree says about this partition (tests/vm/vm.py) */
	parts[1].of_node = of_find_node_by_path("/mt41p-ubi");
	return mtd_device_register(&chip, parts, ARRAY_SIZE(parts));
}
device_initcall(sim_init);
