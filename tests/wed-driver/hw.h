/* SPDX-License-Identifier: GPL-2.0-only */
/* airoha_wed.c with made-up registers of both WEDs, their WDMAs and the WiFi chip,
 * a made-up packet engine, device tree and WiFi driver. For cases.c and reset.c.
 */
#include "airoha_wed.c"

int mod_refs, rcu_held, fail_after = -1, irq_off[256];
bool irq_unlazy[256], irq_masked[256];
int said, seq_len, mapped;
char seq_text[65536];
char kernel_log[16384];
size_t kernel_log_len;
long mem;
bool verbose;
u32 next_phys = 0x90000000;
struct flow_block_cb *the_cb;
const struct mtk_wed_ops *mtk_soc_wed_ops;

static u32 wed[2][0xb00 / 4], wdma[2][0x400 / 4], *chip;
static size_t chip_size = 0x100000;
static u32 bus_timeout = 0x10000000;	/* only to read */
static int bus_timeout_reads;
/* what went into the memory for the last panic */
static char marks[8][64];
static int marked;
static bool dead, log_only;
/* the bits of the first register that always read as 1, for "still at work" */
static struct { u16 reg; u32 bits; } wed_stuck, wdma_stuck;
static int flush_ret, flushes, unbinds, offload_ret, ppe_refs;
static int failures, case_failures;
static u8 last_idx;

/* The same again in the same case says nothing new */
static void say(const char *what)
{
	static char list[16][100];
	static int n;
	int i;

	if (!case_failures++)
		n = 0;
	for (i = 0; i < n; i++)
		if (!strcmp(list[i], what))
			return;
	if (n < ARRAY_SIZE(list))
		snprintf(list[n++], sizeof(list[0]), "%s", what);
	printf("    %s\n", what);
}

#define CK_(line, c) do { if (!(c)) say("line " #line ": " #c); } while (0)
#define CK__(line, c) CK_(line, c)
#define CK(c) CK__(__LINE__, c)

static void done(const char *name)
{
	printf("%s   %s\n", case_failures ? "BAD" : "ok ", name);
	failures += !!case_failures;
	case_failures = 0;
}

/* ---- the hardware ---- */

static int region(void *a, u32 *off)
{
	static const char *const names[] = { "wed0", "wed1", "wdma0", "wdma1",
					     "chip", "scu" };
	struct { void *p; size_t len; } r[] = {
		{ wed[0], sizeof(wed[0]) }, { wed[1], sizeof(wed[1]) },
		{ wdma[0], sizeof(wdma[0]) }, { wdma[1], sizeof(wdma[1]) },
		{ chip, chip_size }, { &bus_timeout, 4 },
	};
	int i;

	for (i = 0; i < ARRAY_SIZE(r); i++) {
		if (a < r[i].p || a >= r[i].p + r[i].len)
			continue;
		*off = a - r[i].p;
		if (verbose && !log_only)
			printf("%-5s %05x ", names[i], *off);
		return i;
	}
	printf("access outside of the registers: %p\n", a);
	abort();
}

/* reset.c looks at every access */
#ifndef watch
#define watch(region, offset, writes, value) do {} while (0)
#endif

u32 readl(void *a)
{
	bool v_ = verbose;
	u32 o, v = *(u32 *)a;
	int r;

	verbose = false;
	r = region(a, &o);
	verbose = v_;

	watch(r, o, false, v);
	bus_timeout_reads += r == 5;
	if (dead)
		return 0xdeadbeef;
	if ((r == 2 || r == 3) && o == wdma_stuck.reg)
		v |= wdma_stuck.bits;
	if (r < 2 && o == wed_stuck.reg)
		v |= wed_stuck.bits;
	if (r < 2 && o == 0x09c)
		v = 0x400000;
	return v;
}

void writel(u32 v, void *a)
{
	u32 o;
	int r = region(a, &o);

	if (verbose && !log_only)
		printf("%08x\n", v);
	watch(r, o, true, v);
	if (r == 5)
		say("the bus timeout is written");

	if (r < 2 && o == 0x008) {	/* reset */
		if (v & BIT(31)) {
			memset(wed[r], 0, sizeof(wed[r]));
			wed[r][0x564 / 4] = 0x04200424;
			/* the polling is on, as on the router */
			wed[r][0x57c / 4] = 0x1000;
		}
		v = 0;
	}
	if (r < 2 && (o == 0x020 || o == 0x200))	/* write 1 to clear */
		v = *(u32 *)a & ~v;
	/* the busy bits can only be read */
	if ((r == 2 || r == 3) && o == 0x204)
		v &= ~(BIT(1) | BIT(3));
	if (r < 2 && (o == 0x208 || o == 0x508))
		v &= ~(BIT(1) | BIT(3));
	if (r < 2 && o == 0xa04)
		v &= ~BIT(3);
	if (r < 2 && o == 0x00c)
		v &= ~(BIT(1) | BIT(3) | BIT(9) | BIT(11));
	*(u32 *)a = v;
}

void *ioremap(u64 phys, size_t len)
{
	CK(phys == 0x1fb00060 && len == 4);
	mapped++;
	return &bus_timeout;
}

void airoha_wed_ops_mark(const char *what)
{
	if (marked < ARRAY_SIZE(marks))
		snprintf(marks[marked], sizeof(marks[0]), "%s", what);
	marked++;
}

/* how often the kernel log has this text */
static int logged(const char *what)
{
	const char *p = kernel_log;
	int n = 0;

	while ((p = strstr(p, what))) {
		p += strlen(what);
		n++;
	}
	return n;
}

static void forget_log(void)
{
	kernel_log[kernel_log_len = 0] = 0;
}

/* ---- the Ethernet driver ---- */

static struct airoha_ppe_dev ppe;
static void *ppe_ret = &ppe;

int airoha_ppe_wdma_flush(u8 i, u16 wcid)
{
	flushes++;
	last_idx = i;
	return flush_ret;
}

struct airoha_ppe_dev *airoha_ppe_get_dev(struct device *d)
{
	if (ppe_ret == &ppe)
		ppe_refs++;
	return ppe_ret;
}

void airoha_ppe_put_dev(struct airoha_ppe_dev *p)
{
	ppe_refs--;
}

int airoha_ppe_dev_setup_tc_block_cb(struct airoha_ppe_dev *p, void *t)
{
	return 0;
}

#ifdef FLOW_UNBIND
void airoha_ppe_dev_flow_unbind(struct airoha_ppe_dev *p)
{
	CK(p == &ppe && !the_cb && !hw_lock.l);
	unbinds++;
}
#endif

/* ---- the device tree and the PCIe ports ---- */

static struct platform_device pd[2] = {
	{ { "wed0" },
	  { { 0x1fa02000, 0x1fa02aff }, { 0x1fa06000, 0x1fa063ff } },
	  { wed[0], wdma[0] }, 67 },
	{ { "wed1" },
	  { { 0x1fa03000, 0x1fa03aff }, { 0x1fa06400, 0x1fa067ff } },
	  { wed[1], wdma[1] }, 68 },
};
static struct device_node port[2] = { { 0x1fa91000 }, { 0x1fa92000 } };
static struct platform_device host[2] = { { { "h0", NULL, &port[0] }, .irq = 39 },
					  { { "h1", NULL, &port[1] }, .irq = 40 } };
static struct pci_host_bridge br[2] = { { { "b0", &host[0].dev } },
					{ { "b1", &host[1].dev } } };
static struct pci_bus bus[2] = { { &br[0] }, { &br[1] } };
static struct pci_dev pci[2] = { { { "p0" }, &bus[0] }, { { "p1" }, &bus[1] } };

/* ---- the WiFi driver ---- */

static struct mtk_wed_device D;

static u32 init_buf(void *p, dma_addr_t a, int token)
{
	*(u32 *)p = token;
	return 76;
}

static int offload_enable(struct mtk_wed_device *w)
{
	return offload_ret;
}

static void fill(int p)
{
	u32 b = 0x22000000;

	memset(&D, 0, sizeof(D));
	D.wlan.pci_dev = &pci[p];
	D.wlan.bus_type = MTK_WED_BUS_PCIE;
	D.wlan.base = chip;
	D.wlan.phy_base = b;
	D.wlan.wpdma_int = b + 0xd7200;
	D.wlan.wpdma_mask = b + 0xd7204;
	D.wlan.wpdma_phys = b + 0xd7000;
	D.wlan.wpdma_tx = b + 0xd7300;
	D.wlan.wpdma_txfree = b + 0xd7410;
	D.wlan.nbuf = 4096;
	D.wlan.token_start = 4096;
	D.wlan.init_buf = init_buf;
	D.wlan.offload_enable = offload_enable;
}

static int attach(int p)
{
	fill(p);
	return mtk_wed_device_attach(&D);
}

#define W(o) wed[1][(o) / 4]
#define M(o) wdma[1][(o) / 4]
#define C(o) chip[(o) / 4]
#define MASK 0xc0c60023

