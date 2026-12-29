// SPDX-License-Identifier: GPL-2.0-only
/*
 * The first start and the small reset of the chip with the WED attached, what comes
 * instead of a full one, and the full one for a trial. The WED driver is the real
 * one, and so are the functions of mt76 that set up and reset the rings, that give
 * the chip up, and that reach its registers (real.c). Made up are
 * - the WED and the WDMA behind it: packets go from the ring of the CPU and from
 *   the ring of the WDMA to the ring of the chip, in the memory and at the indices
 *   that the registers say,
 * - the chip: it fetches from the ring that its registers name, and stops at an
 *   empty descriptor, as it did on the router on 2026-12-27. A full reset clears its
 *   registers. While it is in reset nobody may use it, and once it is lost never
 *   again. Its registers above 1 MB are far[],
 * - its interrupt. With the WED the chip pulls INTx, and only the WED takes that away.
 *   The handler of the PCIe port hears the same line and has nobody to call. If it is
 *   alone with the chip it runs without end,
 * - the firmware: it answers, or it does not. It forgets the marks of RED at its start
 *   and in a small reset. Nobody has measured whether the real one does.
 */
static void look(int region, unsigned int offset, _Bool writes, unsigned int value);
#define watch look
#include "hw.h"
#include "mt76.h"
#include "real.c"

/* the macro needs a pointer */
static u32 MT_MCU_CMD_OF(struct mt7915_dev *dev)
{
	return MT_MCU_CMD;
}

#define CPU0 1000	/* packets of the CPU for 2.4 GHz, their first number */
#define CPU1 2000
#define NAT1 3000	/* of the hardware NAT for 5 GHz */

static struct mt7915_dev dev;
static struct mt76_phy phy5;
static struct mt7915_phy phy5_7915;
static struct ieee80211_hw hw24, hw5;
static bool up[2];		/* as mac80211 sees the bands */
static struct mtk_wed_device *const wd = &dev.mt76.mmio.wed;
/* the two functions of the chip, each on its own port. mt76 uses the second one only
 * without a WED
 */
#define MAIN pci[1]
#define SECOND pci[0]
struct mt7915_hif hifs[2] = { { &SECOND.dev } };
bool has_msi;
void *window_of_chip;
static bool wed_enable;
#define PORT_LINE 40		/* of the PCIe port with the main function */
/* Two locks keep the handler of the port from running without end, and each has to do
 * on its own: a chip that has crashed may not hear pci_intx(0), and the line of the
 * port could stay on.
 */
static bool chip_is_deaf, line_stays_on;
static bool mask_by_mt76;	/* and not by the WED driver */
static bool starting;		/* no command has gone to the chip yet */
int devices_held;
unsigned long jiffies = 1000;
static u32 *chip_reg(u32 reg);

static bool in_reset, firmware;
static bool silent_load;	/* the firmware gives no answer while it is loaded */
static bool stays_on;		/* it does not stop when the driver goes */
static bool two_starts;
static int resets, runs, fw_fails, l1_fails_at, restarts, uevents, closed, probes;
static bool want_restart;
static int got[4000];
/* From this access to a register of the chip, the WED or the WDMA on the chip is lost,
 * as when an interrupt on the other CPU says so in the middle of something. 0: never
 */
static int lose_at, accesses;
static bool lose_at_the_end;	/* of a full reset, when mac80211 may send again */
static bool rtnl;

/* the second processor of the chip: the marks of RED. What it has before mt76 sends
 * some is not known, NO_MARKS is made up
 */
#define NO_MARKS 0xffff
static struct { u16 high, low; } wa;
static int refused;

#define W(o) wed[1][(o) / 4]
#define M(o) wdma[1][(o) / 4]
#define C(o) chip[(o) / 4]

/* ---- memory, by its bus address ---- */

static struct { u32 phys; void *v; size_t s; } memory[64];
static int memories;

void coherent(u32 phys, void *v, size_t s)
{
	assert(memories < ARRAY_SIZE(memory));
	memory[memories].phys = phys;
	memory[memories].v = v;
	memory[memories++].s = s;
}

static struct mt76_desc *ring(u32 phys)
{
	int i;

	for (i = 0; i < memories; i++)
		if (memory[i].phys == phys)
			return memory[i].v;
	return NULL;
}

/* ---- the chip ---- */

/* What of the WED may still use the chip or a packet buffer */
static void look_for_work(void)
{
	static const struct { u16 reg; u32 bits; const char *what; } on[] = {
		{ 0x208, 0x5, "the DMA of the WED" },
		{ 0x508, 0x5, "the drivers of the WED for the rings of the chip" },
		{ 0xa04, 0x4, "the driver of the WED for the WDMA" },
		{ 0x00c, 0x5, "the interrupt agents of the WED" },
		{ 0x00c, 0x500, "the buffer manager of the WED" },
		{ 0x57c, 0x1000, "the polling of the PCIe port" },
		{ 0x570, ~0u, "the interrupt trigger of the WED" },
		{ 0x204, ~0u, "the interrupt mask of the WED" },
		{ 0x524, ~0u, "the interrupt mask of the WED for the chip" },
	};
	char text[96];
	int i;

	for (i = 0; i < ARRAY_SIZE(on); i++)
		if (W(on[i].reg) & on[i].bits) {
			snprintf(text, sizeof(text), "the chip goes into reset with %s on",
				 on[i].what);
			say(text);
		}
	if (wd->ops->chip_lost && ((*chip_reg(MT_WFDMA_HOST_CONFIG) & MT_WFDMA_HOST_CONFIG_WED) ||
				   *chip_reg(MT_WFDMA_WED_CTXD_UNKNOWN)))
		say("the chip goes into reset in its WED mode");
	if (M(0x204) & 4)
		say("the chip goes into reset with the WDMA on");
	if (wd->running)
		say("the chip goes into reset, and new flows are allowed");
	if (!irq_off[wd->irq])
		say("the chip goes into reset with the interrupt line of the WED on");
	if (C(0xd7204))
		say("the chip goes into reset with its interrupts on");
	if (dev.mt76.irq_tasklet.pending)
		say("the chip goes into reset with a tasklet to come");
	if (wed_stuck.bits || wdma_stuck.bits)
		say("the chip goes into reset with the WED at work");
	if (C(0xd4208) & 5)
		say("the chip goes into reset with its own DMA on");
}

/* What the unit has to forget in every reset: while the DMA behind it is off, and the
 * bit has to go away again. The made-up hardware would not mind.
 */
enum { OF_WED = 1, OF_WDMA = 3 };
static struct {
	u8 region;
	u16 reg;
	u32 bits;
	u16 dma;
	u32 on;
	const char *what;
	enum { NOT_YET, BEGUN, DONE } state;
} forget[] = {
	{ OF_WED, 0x20c, 0xf, 0x208, BIT(0), "the indices of the rings from the CPU" },
	{ OF_WED, 0x20c, BIT(17), 0x208, BIT(2), "the index of the ring with TX-free events" },
	{ OF_WED, 0x50c, 0x3000f, 0x508, 0x5, "the indices of the rings in the chip" },
	{ OF_WED, 0xa08, 0x3030000, 0xa04, BIT(2), "the indices towards the WDMA" },
	{ OF_WDMA, 0x208, 0x30000, 0x204, BIT(2), "the indices of the WDMA" },
	{ OF_WED, 0x008, BIT(4), 0x00c, BIT(10), "the tokens that come back" },
	{ OF_WED, 0x008, BIT(0), 0x00c, BIT(8), "the buffer manager" },
};
#define BUFFERS (ARRAY_SIZE(forget) - 1)
static bool txfree_zero, buffers_twice;
static u32 parts;	/* the parts of the unit that were reset */

static void forget_begin(void)
{
	int i;

	for (i = 0; i < ARRAY_SIZE(forget); i++)
		forget[i].state = NOT_YET;
	txfree_zero = buffers_twice = false;
	parts = 0;
}

static void forget_look(int region, u32 offset, u32 value)
{
	char text[96];
	int i;

	for (i = 0; i < ARRAY_SIZE(forget); i++) {
		if (region != forget[i].region || offset != forget[i].reg)
			continue;
		if ((value & forget[i].bits) != forget[i].bits) {
			if (forget[i].state == BEGUN)
				forget[i].state = DONE;
			continue;
		}
		if ((region == OF_WED ? W(forget[i].dma) : M(forget[i].dma)) & forget[i].on) {
			snprintf(text, sizeof(text), "%s: reset while they are used",
				 forget[i].what);
			say(text);
		}
		/* 0x008 clears its bits by itself */
		forget[i].state = offset == 0x008 ? DONE : BEGUN;
	}
	if (region != OF_WED)
		return;
	if (offset == 0x008)
		parts |= value;
	if (offset == 0x418 && !value)
		txfree_zero = true;
	/* the buffer manager gets its memory between two resets */
	if (offset == 0x084) {
		buffers_twice = forget[BUFFERS].state == DONE;
		forget[BUFFERS].state = NOT_YET;
	}
}

static void forget_end(void)
{
	char text[96];
	int i, n;

	for (i = 0; i < ARRAY_SIZE(forget); i++)
		if (forget[i].state != DONE) {
			snprintf(text, sizeof(text), "%s: %s", forget[i].what,
				 forget[i].state ? "the reset does not end" : "no reset");
			say(text);
		}
	if (!buffers_twice)
		say("the buffer manager gets its memory without a reset before it");
	if (!txfree_zero)
		say("the CPU index of the ring with TX-free events is not set to 0");
	for (i = 0; i < 2; i++) {
		struct mtk_wed_ring *r[] = { &wd->tx_ring[i], &wd->rx_wdma[i] };

		for (n = 0; n < r[0]->size + r[1]->size; n++) {
			struct mtk_wdma_desc *d = n < r[0]->size ? &r[0]->desc[n] :
						  &r[1]->desc[n - r[0]->size];

			if (d->buf0 || d->buf1 || d->info || d->ctrl != BIT(31)) {
				say(n < r[0]->size ?
				    "old packets are left in the ring to the chip" :
				    "old packets are left in the ring of the WDMA");
				break;
			}
		}
	}
}

/* where a register is in the window of the chip, those above 1 MB behind the others */
static u32 far[64];

static u32 window(u32 reg)
{
	int i;

	if (reg < 0x100000)
		return reg;
	for (i = 0; far[i] && far[i] != reg; i++)
		;
	assert(i < ARRAY_SIZE(far) - 1);
	far[i] = reg;
	return 0x100000 + i * 4;
}

static u32 *chip_reg(u32 reg)
{
	return &C(window(reg));
}

static bool by_mt76;	/* through mdev->bus */

/* Can the chip pull the line, and does only the handler of the PCIe port hear it? */
static void look_for_storm(void)
{
	bool pulls = C(0xd7204) && (chip_is_deaf || !(MAIN.command & 0x400));
	bool port_hears = line_stays_on || !irq_masked[PORT_LINE];
	bool wed_hears = (W(0x00c) & 1) && (W(0x57c) & 0x1000);

	/* a WED of others, see other_wed() */
	if (wd->ops && !wd->ops->chip_lost)
		return;
	if (pulls && port_hears && !wed_hears)
		say("the chip can pull its line, and only the handler of the port hears it");
}

/* every access to a register, before a write takes effect */
static void look(int region, u32 offset, bool writes, u32 value)
{
	bool is_reset = region == 4 && offset == window(MT_WF_SUBSYS_RST);

	look_for_storm();
	if (region == 4 && offset == 0xd7204 && writes && by_mt76)
		mask_by_mt76 = true;
	if (region == 4 && dev.mt76.mmio.lost)
		say(by_mt76 ? "mt76 uses a chip that is lost" :
			      "a ring or the WED driver uses a chip that is lost");
	if (lose_at && !starting && ++accesses == lose_at)
		CK(mt7915_mac_chip_lost(&dev, "the test"));
	if (region == 4) {
		if (in_reset && !is_reset && (writes || !by_mt76))
			say("somebody uses the chip in its reset");
		if (is_reset && writes && (value & 1) && !in_reset) {
			if (mtk_wed_device_active(wd))
				look_for_work();
			in_reset = true;
			firmware = false;
			resets++;
			memset(&C(0xd0000), 0, 0x10000);
		} else if (is_reset && writes && !(value & 1)) {
			in_reset = false;
		}
	}
	if (writes)
		forget_look(region, offset, value);
	/* somebody reads txinfo in the middle of a full reset */
	if (writes && region == OF_WED && offset == 0x570 && !value && !hw_lock.l) {
		struct seq_file s = { wd->hw };

		seq_len = 0;
		wed_txinfo_show(&s, NULL);
		if (strcmp(seq_text, "full reset of the WiFi chip\n") && !wed_chip_lost(wd))
			say("txinfo reads the registers in the middle of a full reset");
		if (wed_chip_lost(wd) && !strstr(seq_text, "the WiFi chip is lost"))
			say("txinfo does not say that the chip is lost");
	}
}

/* mdev->bus: the real functions of mmio.c */
static u32 rr(struct mt76_dev *d, u32 reg)
{
	u32 val;

	by_mt76 = true;
	val = mt76_mmio_rr(d, window(reg));
	by_mt76 = false;
	return val;
}

static void wr(struct mt76_dev *d, u32 reg, u32 val)
{
	by_mt76 = true;
	mt76_mmio_wr(d, window(reg), val);
	by_mt76 = false;
}

static u32 rmw(struct mt76_dev *d, u32 reg, u32 mask, u32 val)
{
	by_mt76 = true;
	val = mt76_mmio_rmw(d, window(reg), mask, val);
	by_mt76 = false;
	return val;
}

static void memcpy_fromio(void *to, void *from, size_t len)
{
	size_t i;

	for (i = 0; i + 4 <= len; i += 4)
		*(u32 *)(to + i) = readl(from + i);
}

bool ____mt76_poll_msec(struct mt76_dev *d, u32 offset, u32 mask, u32 val,
			int timeout, int tick)
{
	return (rr(d, offset) & mask) == val;
}

static void wa_begins(void)
{
	wa.high = NO_MARKS;
	wa.low = NO_MARKS;
}

/* the firmware can only be loaded when interrupts and the rings of the CPU work */
static int mt7915_load_firmware(struct mt7915_dev *d)
{
	if (mt7915_chip_is_lost(d))
		return -EIO;
	if (silent_load) {
		d->mt76.mcu_ops->mcu_parse_response(&d->mt76, MCU_CMD(PATCH_SEM_CONTROL),
						    NULL, 1);
		return -ETIMEDOUT;
	}
	if (fw_fails) {
		fw_fails--;
		return -ETIMEDOUT;
	}
	if (mtk_wed_device_active(wd)) {
		if (irq_off[wd->irq] || !W(0x204) || W(0x208) != 5)
			say("no interrupts for the firmware");
		/* at the first start there are no flows yet */
		if (d->recovery.hw_init_done &&
		    ((M(0x204) & 4) || (W(0xa04) & 4) || wd->running))
			say("the hardware NAT sends before the firmware is loaded");
	}
	firmware = true;
	*chip_reg(MT_TOP_MISC) = 7;
	wa_begins();
	return 0;
}

/* the driver goes, and stops the firmware */
static void mt76_connac_mcu_restart(struct mt76_dev *d)
{
	CK(!d->mmio.lost);
	if (mt76_mcu_send_msg(d, MCU_CMD(PATCH_SEM_CONTROL), "", 1, false) || stays_on)
		return;
	firmware = false;
	*chip_reg(MT_TOP_MISC) = 1;
}

/* mt76_mcu_skb_send_and_get_msg(), and the firmware */
int mt76_mcu_send_msg(struct mt76_dev *d, int cmd, const void *data, int len, bool wait)
{
	const u32 *arg = data;
	bool read = cmd & MT76_MCU_CMD_READ, lost = false;
	int ret = 0;

	cmd &= ~MT76_MCU_CMD_READ;
	if (d->bus_hung) {
		ret = -EIO;
	} else if (test_bit(MT76_MCU_RESET, &d->phy.state)) {
		refused++;
		ret = -ESHUTDOWN;
	} else if (!firmware) {
		lost = wait;
	} else if (cmd == MCU_WA_PARAM_CMD(SET) && arg[0] == MCU_WA_PARAM_RED_SETTING) {
		assert(((const u8 *)data)[12] == 2);
		memcpy(&wa.high, data + 20, 2);
		memcpy(&wa.low, data + 22, 2);
	}
	if (lost)
		ret = d->mcu_ops->mcu_parse_response(d, cmd, NULL, 1);
	if (!read && ret)
		d->mcu_ops->mcu_cmd_lost(d, cmd);
	return ret;
}

static int mt7915_run(struct ieee80211_hw *hw)
{
	int ret;

	runs++;
	ret = mt76_mcu_send_msg(&dev.mt76, MCU_EXT_CMD(SET_RX_PATH), "", 1, true);
	if (!ret)
		set_bit(MT76_STATE_RUNNING, hw == &hw24 ? &dev.mphy.state : &phy5.state);
	return ret;
}

static void mt76_connac_mcu_set_pm(struct mt76_dev *d, int band, int on)
{
	mt76_mcu_send_msg(d, MCU_EXT_CMD(SET_RX_PATH), "", 1, true);
}

/* what somebody else does while the small reset waits for the firmware */
static void (*meanwhile)(void);

/* The small reset: the firmware stops its DMA when it hears that the driver has */
static bool mt7915_wait_reset_state(struct mt7915_dev *d, u32 state)
{
	static const u32 order[] = { MT_MCU_CMD_RESET_DONE, MT_MCU_CMD_RECOVERY_DONE,
				     MT_MCU_CMD_NORMAL_STATE };

	if (state == MT_MCU_CMD_RESET_DONE) {
		if (mtk_wed_device_active(wd) &&
		    ((W(0x208) & 5) || (M(0x204) & 4) || !C(0xd7204)))
			say("the small reset: the WED sends, or the firmware is not heard");
		C(0xd4208) &= ~5;
	} else if (state == MT_MCU_CMD_RECOVERY_DONE) {
		wa_begins();
		if (meanwhile)
			meanwhile();
	}
	return (!l1_fails_at || state != order[l1_fails_at - 1]) && !d->recovery.restart;
}

/* ---- the rest of mt76 and the kernel ---- */

static void napi_enable(struct napi_struct *n)
{
	if (n->on)
		say("NAPI is switched on twice");
	n->on = true;
}

static void napi_disable(struct napi_struct *n)
{
	if (!n->on)
		say("NAPI is switched off twice: this waits forever");
	n->on = false;
}

/* the thread that sends: parked twice is a warning in the kernel log */
static void worker(struct mt76_dev *d, bool on)
{
	if (d->worker_on == on)
		say(on ? "the TX thread is started twice" : "the TX thread is stopped twice");
	d->worker_on = on;
}

static void run_tasklet(void)
{
	dev.mt76.irq_tasklet.pending = false;
	mt7915_irq_tasklet(&dev.mt76.irq_tasklet);
}

static void tasklet_kill(struct tasklet_struct *t)
{
	if (t->pending)
		run_tasklet();
}

/* The firmware says something, and the interrupt comes: the handler, then the tasklet.
 * With a WED it comes through the WED.
 */
static void interrupt_of_firmware(u32 what)
{
	*chip_reg(MT_MCU_CMD_OF(&dev)) = what;
	if (mtk_wed_device_active(wd))
		W(0x200) |= MT_INT_MCU_CMD;
	else
		C(0xd4200) |= MT_INT_MCU_CMD;
	mt7915_irq_handler(0, &dev);
	CK(!mtk_wed_device_active(wd) || !W(0x204));
	run_tasklet();
	*chip_reg(MT_MCU_CMD_OF(&dev)) = 0;
	C(0xd4200) = 0;
}

static void rtnl_lock(void)
{
	/* whoever has it may wait for the mutex of mt76 */
	CK(!rtnl && !dev.mt76.mutex.l && !hw_lock.l);
	rtnl = true;
}

static void rtnl_unlock(void)
{
	rtnl = false;
}

static void tell_userspace(const char *action, char **env)
{
	CK(!strcmp(action, KOBJ_CHANGE) && !strcmp(env[0], "MT7915_CHIP=lost") && !env[1]);
	uevents++;
}

/* Memory that the chip or the WED may write to goes back to the kernel */
static void freeing(const char *what)
{
	char text[96];

	/* Once the driver goes and has stopped the firmware, nobody can say any more
	 * that the chip is lost.
	 */
	if (!dev.recovery.hw_init_done)
		lose_at = 0;
	if (!dev.mt76.mmio.lost)
		return;
	/* In a small reset the firmware has said that its DMA is off, and it stays
	 * off until the driver has written to the chip.
	 */
	snprintf(text, sizeof(text), "the chip can still write to memory: %s", what);
	if (((MAIN.command | (hifs[0].used ? 0 : SECOND.command)) & 4) && (C(0xd4208) & 5))
		say(text);
	/* in a small reset the WED runs again by then, as always */
	snprintf(text, sizeof(text), "the WED can still write to memory: %s", what);
	if (!dev.recovery.hw_init_done && mtk_wed_device_active(wd) && ((W(0x208) & 5) || (W(0x508) & 5) || (M(0x204) & 4)))
		say(text);
}

void mt76_dma_cleanup(struct mt76_dev *d)
{
	worker(d, false);
	napi_disable(&d->tx_napi);
	freeing("the rings");
	if (mtk_wed_device_active(wd))
		mtk_wed_device_detach(wd);
}

static void queue_work(int wq, struct work_struct *w)
{
	w->queued = true;
}

static void msleep(int ms)
{
}

static void ieee80211_restart_hw(struct ieee80211_hw *hw)
{
	/* a lost chip: it would only bring the next commands */
	CK(!dev.mt76.mmio.lost);
	restarts++;
	want_restart = true;
}

int mt76_dma_rx_fill(struct mt76_dev *d, struct mt76_queue *q, bool direct)
{
	q->head = q->ndesc - 1;
	mt76_dma_kick_queue(d, q);
	return 0;
}

static struct mt76_queue *mt76_init_queue(struct mt76_dev *d, int qid, int idx, int n,
					  int ring_base, void *wed, u32 flags)
{
	struct mt76_queue *q = calloc(1, sizeof(*q));

	q->flags = flags;
	q->wed = wed;
	return d->queue_ops->alloc(d, q, idx, n, 0, ring_base) ? ERR_PTR(-ENOMEM) : q;
}

static int init_queues(struct mt76_dev *d, int (*poll)(struct napi_struct *, int))
{
	int i;

	mt76_for_each_q_rx(d, i) {
		mt76_dma_rx_fill(d, &d->q_rx[i], false);
		napi_enable(&d->napi[i]);
	}
	return 0;
}

static void rx_cleanup(struct mt76_dev *d, struct mt76_queue *q)
{
}

static const struct mt76_bus_ops bus_ops = { .rr = rr, .wr = wr, .rmw = rmw };
static const struct mt76_queue_ops queue_ops = {
	.init = init_queues,
	.alloc = mt76_dma_alloc_queue,
	.rx_reset = mt76_dma_rx_reset,
	.tx_cleanup = mt76_dma_tx_cleanup,
	.rx_cleanup = rx_cleanup,
	.kick = mt76_dma_kick_queue,
	.reset_q = mt76_dma_queue_reset,
};

/* ---- mac80211 ---- */

static struct ieee80211_hw *const hws[2] = { &hw24, &hw5 };

static void wifi_up(void)
{
	int i;

	for (i = 0; i < 2; i++)
		if (!up[i])
			up[i] = !mt7915_start(hws[i]);
}

static void wifi_down(void)
{
	int i;

	for (i = 0; i < 2; i++) {
		if (up[i])
			mt7915_stop(hws[i], false);
		up[i] = false;
	}
}

static void cfg80211_shutdown_all_interfaces(void *wiphy)
{
	int i;

	CK(rtnl && !dev.mt76.mutex.l);
	for (i = 0; i < 2; i++) {
		if (hws[i]->wiphy != wiphy)
			continue;
		closed++;
		if (up[i])
			mt7915_stop(hws[i], false);
		up[i] = false;
	}
}

/* ieee80211_reconfig() after a full reset. A band that does not start is closed, and
 * the driver hears nothing of that.
 */
static void mac80211(void)
{
	int i;

	for (i = 0; i < 2; i++) {
		if (!up[i])
			continue;
		up[i] = !mt7915_start(hws[i]);
		if (up[i])
			mt7915_reconfig_complete(hws[i], IEEE80211_RECONFIG_TYPE_RESTART);
	}
}

/* What the real probe in pci.c calls. That resets the chip first, then the WED is
 * attached, and it starts a second time without a WED when the first start fails.
 */
static struct mt7915_dev *mt7915_mmio_probe(struct device *pdev, void *base, u32 id)
{
	CK(pdev == &MAIN.dev && base == chip);
	probes++;
	memories = 0;
	memset(&dev, 0, sizeof(dev));
	far[0] = MT_WF_SUBSYS_RST;
	phy5.state = 0;
	phy5_7915.wed_hold = false;
	hw24.priv = &dev.mphy;
	hw5.priv = &phy5;
	dev.mphy.priv = &dev.phy;
	dev.reg.reg_rev = mt7916_reg;
	dev.reg.offs_rev = mt7916_offs;
	dev.mt76.dev = dev.mt76.dma_dev = &MAIN.dev;
	dev.mt76.worker_on = true;
	hw24.wiphy = &hw24;
	hw5.wiphy = &hw5;
	dev.mt76.bus = &bus_ops;
	dev.mt76.queue_ops = &queue_ops;
	dev.mt76.mmio.regs = chip;
	dev.mt76.phy.dev = phy5.dev = &dev.mt76;
	dev.phy.mt76 = &dev.mphy;
	dev.phy.dev = phy5_7915.dev = &dev;
	dev.mphy.hw = &hw24;
	phy5.hw = &hw5;
	phy5.priv = &phy5_7915;
	phy5.band_idx = MT_BAND1;
	phy5_7915.mt76 = &phy5;
	dev.mt76.phys[MT_BAND1] = &phy5;
	dev.dbdc_support = true;
	in_reset = false;
	return &dev;
}

static int mt7915_mmio_wed_init(struct mt7915_dev *d, void *pdev, bool pci, int *irq)
{
	if (!wed_enable)
		return 0;
	fill(1);
	*wd = D;
	if (mtk_wed_device_attach(wd))
		return 0;
	*irq = wd->irq;
	d->mt76.dma_dev = wd->dev;
	return 1;
}

/* the one that is free */
static struct mt7915_hif *mt7915_pci_init_hif2(struct pci_dev *pdev)
{
	CK(!hifs[0].used);
	hifs[0].used = true;
	get_device(hifs[0].dev);
	return &hifs[0];
}

static int mt7915_register_device(struct mt7915_dev *d)
{
	int err;

	set_bit(MT76_STATE_INITIALIZED, &dev.mphy.state);
	CK(!mt7915_dma_init(&dev, &phy5_7915));
	/* until here nobody asks the firmware, so nobody can say that it is lost */
	starting = false;
	err = mt7915_mcu_init(&dev);
	if (err) {
		mt7915_stop_hardware(&dev);
		return err;
	}
	mt7915_set_hw_init_done(&dev, true);
	return 0;
}

static int start_driver(bool with_wed)
{
	struct pci_device_id id = { 0x7906 };
	int err;

	wed_enable = with_wed;
	probes = 0;
	forget_log();
	err = mt7915_pci_probe(&MAIN, &id);
	if (!err)
		wifi_up();
	runs = 0;
	return err;
}

/* a router that has just started */
static void restart_router(void)
{
	CK(!hw_list[1]->wed_dev);
	in_reset = firmware = has_msi = false;
	MAIN.command = SECOND.command = 6;
	hifs[0].used = hifs[0].intx_off = mask_by_mt76 = false;
	devices_held = 0;
	MAIN.error_state = SECOND.error_state = pci_channel_io_normal;
	hifs[1].dev = &MAIN.dev;	/* no other chip */
	hifs[1].used = true;
	lose_at = 0;
	want_restart = false;
	restarts = uevents = closed = marked = 0;
	memset(chip, 0, chip_size);
	irq_off[PORT_LINE] = 0;
	irq_unlazy[PORT_LINE] = irq_masked[PORT_LINE] = false;
	the_driver->remove(&pd[1]);
	CK(!the_driver->probe(&pd[1]));
}

static void probe(bool with_wed)
{
	restart_router();
	CK(!start_driver(with_wed));
	CK(dev.dbdc_support && mtk_wed_device_active(wd) == with_wed);
}

/* mt7915_unregister_device() */
static void unload(void)
{
	mt7915_set_hw_init_done(&dev, false);
	dev.reset_work.queued = dev.dump_work.queued = false;
	want_restart = false;
	wifi_down();
	mt7915_put_hif2(dev.hif2);
	mt7915_stop_hardware(&dev);
	pci_free_irq_vectors(&MAIN);
	CK(!hw_lock.l && !dev.mt76.mutex.l && !mtk_wed_device_active(wd));
}

/* ---- packets ---- */

/* the CPU sends, mt76_dma_add_buf() and mt76_dma_kick_queue() */
static void cpu_sends(struct mt76_queue *q, int number)
{
	struct mt76_desc *d = &q->desc[q->head];

	d->buf0 = number;
	d->ctrl = 0x4c0000;
	q->head = (q->head + 1) % q->ndesc;
	mt76_dma_kick_queue(&dev.mt76, q);
}

static bool to_chip(int i, u32 number)
{
	u32 o = i * 16, head = W(0x608 + o);
	struct mt76_desc *out = ring(W(0x600 + o));

	if (!out || !W(0x604 + o))
		return false;
	out[head].buf0 = number;
	out[head].ctrl = 0x4c0000;
	W(0x608 + o) = (head + 1) % W(0x604 + o);
	if (W(0x508) & 1)
		C(0xd7308 + o) = W(0x608 + o);
	return true;
}

/* the hardware NAT sends one packet to 5 GHz */
static bool nat_sends(int number)
{
	u32 rx = M(0x100 + 16);

	if (!(M(0x204) & 4) || !(W(0xa04) & 4) || !(W(0x00c) & 0x100))
		return false;
	if (!ring(rx) || rx != W(0x900 + 16)) {
		say("WDMA and WED do not have the same ring");
		return false;
	}
	return to_chip(1, number);
}

static void hardware(void)
{
	int i, n;

	/* the ring of the CPU, copied to the ring of the chip */
	for (i = 0; i < 2 && (W(0x208) & 1); i++) {
		struct mt76_desc *in = ring(W(0x300 + i * 16));
		u32 *dma = &W(0x30c + i * 16);

		for (n = 0; in && *dma != W(0x308 + i * 16) && n < 5000; n++) {
			struct mt76_desc d = in[*dma];

			in[*dma].ctrl |= MT_DMA_CTL_DMA_DONE;
			*dma = (*dma + 1) % W(0x304 + i * 16);
			to_chip(i, d.ctrl & MT_DMA_CTL_DMA_DONE ? 0 : d.buf0);
		}
	}
	for (i = 0; i < 2 && (C(0xd4208) & 1); i++) {
		struct mt76_desc *in = ring(C(0xd7300 + i * 16));
		u32 *dma = &C(0xd730c + i * 16);

		for (n = 0; in && *dma != C(0xd7308 + i * 16) && n < 5000; n++) {
			struct mt76_desc *d = &in[*dma];

			if (!d->buf0 || d->buf0 >= ARRAY_SIZE(got) ||
			    (d->ctrl & MT_DMA_CTL_DMA_DONE))
				break;
			got[d->buf0]++;
			d->ctrl |= MT_DMA_CTL_DMA_DONE;
			*dma = (*dma + 1) % C(0xd7304 + i * 16);
		}
	}
}

static void once(const char *who, int first, int count)
{
	int i, none = 0, twice = 0;
	char text[96];

	for (i = first; i < first + count; i++) {
		none += !got[i];
		twice += got[i] > 1;
	}
	if (none || twice) {
		snprintf(text, sizeof(text),
			 "packets of %s: %d of %d do not arrive, %d twice",
			 who, none, count, twice);
		say(text);
	}
}

/* Packets on every way, each has to come to the chip once. An odd number, so that
 * the next reset finds the rings somewhere in the middle.
 */
static void traffic(bool flows)
{
	int i, sent = 0;

	memset(got, 0, sizeof(got));
	for (i = 0; i < 103; i++) {
		cpu_sends(dev.mphy.q_tx[0], CPU0 + i);
		cpu_sends(phy5.q_tx[0], CPU1 + i);
		hardware();
		sent += nat_sends(NAT1 + i);
		hardware();
	}
	once("the CPU for 2.4 GHz", CPU0, 103);
	once("the CPU for 5 GHz", CPU1, 103);
	if (flows)
		once("the hardware NAT", NAT1, 103);
	else if (sent)
		say("the hardware NAT sends");
}

/* ---- what has to be true ---- */

/* Three different rings: CPU -> WED is the memory of mt76, WED -> chip the one of
 * the WED driver, and the chip reads the same.
 */
static void rings(void)
{
	struct mt76_queue *q[2] = { dev.mphy.q_tx[0], phy5.q_tx[0] };
	u32 txfree = dev.mt76.q_rx[MT_RXQ_MAIN_WA].desc_dma;
	int i;

	for (i = 0; i < 2; i++) {
		u32 o = i * 16;

		CK(W(0x300 + o) == q[i]->desc_dma);
		CK(W(0x304 + o) == q[i]->ndesc);
		CK(W(0x308 + o) == q[i]->head);
		CK(W(0x600 + o) == wd->tx_ring[i].desc_phys);
		CK(C(0xd7300 + o) == W(0x600 + o) && C(0xd7304 + o) == W(0x604 + o));
		CK(W(0x300 + o) != W(0x600 + o));
		CK(C(0xd7308 + o) == W(0x608 + o));
		CK(W(0x900 + o) == wd->rx_wdma[i].desc_phys);
		CK(M(0x100 + o) == W(0x900 + o) && M(0x104 + o) == W(0x904 + o));
	}
	CK(txfree && W(0x410) == txfree && W(0x710) == txfree && C(0xd7410) == txfree);
	CK(W(0x418) == C(0xd7418) && W(0x718) == C(0xd7418));
}

/* The firmware has the marks of mt76, below the 4096 packets that there are */
static void has_marks(void)
{
	CK(wa.high == 3840 && wa.low == 2304);
}

static void works(bool flows)
{
	int i;

	mt76_for_each_q_rx(&dev.mt76, i)
		CK(dev.mt76.napi[i].on);
	CK(dev.mt76.tx_napi.on && !in_reset && firmware);
	CK(!test_bit(MT76_RESET, &dev.mphy.state) &&
	   !test_bit(MT76_MCU_RESET, &dev.mphy.state));
	CK((C(0xd4208) & 5) == 5);
	CK(!dev.mt76.mutex.l && !hw_lock.l);
	CK(dev.mt76.mmio.irqmask && (!dev.hif2 || C(0xd8204) == dev.mt76.mmio.irqmask));
	/* with a WED nobody clears the interrupts that come past it */
	CK(C(0xd4204) == (mtk_wed_device_active(wd) ? 0 : dev.mt76.mmio.irqmask));
	CK(up[0] && up[1] && !dev.phy.wed_hold && !phy5_7915.wed_hold);
	CK(test_bit(MT76_STATE_RUNNING, &dev.mphy.state) &&
	   test_bit(MT76_STATE_RUNNING, &phy5.state));
	CK(!dev.reset_work.queued && !dev.dump_work.queued && !dev.recovery.restart);
	CK(dev.mt76.worker_on && !dev.mt76.mmio.lost && !dev.mt76.bus_hung && !want_restart);
	CK(!uevents && !closed);
	/* the line of the port: for the MSI without a WED, and the WED asks the port */
	CK(!irq_off[PORT_LINE] && !irq_masked[PORT_LINE]);
	/* with a WED the main function pulls INTx, and nobody hears the second one */
	CK((MAIN.command & 0x404) == (mtk_wed_device_active(wd) ? 4 : 0x404));
	CK((SECOND.command & 0x404) == (mtk_wed_device_active(wd) ? 0x404 : 4));
	if (!mtk_wed_device_active(wd)) {
		/* the firmware is left as it is */
		CK(wa.high == NO_MARKS && wa.low == NO_MARKS);
		return;
	}
	has_marks();
	rings();
	CK(!irq_off[wd->irq] && W(0x204) && W(0x524) && C(0xd7204));
	CK(wd->running == flows && !!(M(0x204) & 4) == flows);
	CK(W(0x208) == 5 && W(0x508) == 5 && W(0x57c) == 0x1000 && W(0x570) == 0x10000);
	traffic(flows);
	rings();
}

/* The queued work, once. mt7915_mac_dump_work() ends with the reset. */
static void reset_once(void)
{
	CK(!dev.mt76.mmio.lost || !wd->running);
	CK(dev.reset_work.queued || dev.dump_work.queued);
	dev.reset_work.queued = dev.dump_work.queued = false;
	mt7915_mac_reset_work(&dev.reset_work);
	run_tasklet();
	CK(!dev.recovery.hw_full_reset && !dev.mt76.mutex.l && !rtnl);
}

/* What goes on by itself: the queued work, and mac80211 after ieee80211_restart_hw().
 * Returns after how many turns it is quiet, or 60 if it never is.
 */
static int settle(void)
{
	int n;

	for (n = 0; n < 60; n++) {
		if (dev.reset_work.queued || dev.dump_work.queued)
			reset_once();
		else if (want_restart)
			want_restart = false, mac80211();
		else
			break;
	}
	return n;
}

/* packets of the time before the reset, in the memory of the WED */
static void old_packets(void)
{
	int i;

	for (i = 0; i < 2 && mtk_wed_device_active(wd); i++) {
		memset(wd->tx_ring[i].desc, 0x5a, wd->tx_ring[i].size * 16);
		memset(wd->rx_wdma[i].desc, 0x5a, wd->rx_wdma[i].size * 16);
	}
	forget_begin();
}

static void small_reset(void)
{
	old_packets();
	interrupt_of_firmware(MT_MCU_CMD_STOP_DMA);
	if (dev.reset_work.queued)
		reset_once();
	if (mtk_wed_device_active(wd) && !l1_fails_at && !wed_stuck.bits &&
	    !wdma_stuck.bits && !dev.mt76.mmio.lost)
		forget_end();
}

static int echo(const char *number)
{
	struct file f = { &dev.phy };

	return mt7915_sys_recovery_set(&f, number, 1, NULL);
}

/* ieee80211_wake_queues() */
static void woken(void)
{
	if (lose_at_the_end)
		CK(mt7915_mac_chip_lost(&dev, "the test"));
	lose_at_the_end = false;
}

/* the switch for a trial, in debugfs */
static int allow(const char *text)
{
	struct file f = { &dev };

	return mt7915_wed_trial_set(&f, text, strlen(text), NULL);
}

#define THE_WORDS "one full reset with the WED attached, the router may stop\n"

/* `echo 7`: the reset, without what mac80211 does after it. With a WED only in a
 * trial.
 */
static void begin_full_reset(void)
{
	old_packets();
	if (mt7915_wed_no_reset(&dev))
		CK(allow(THE_WORDS) == strlen(THE_WORDS));
	CK(echo("7") == 1);
	/* an interrupt has just come */
	tasklet_schedule(&dev.mt76.irq_tasklet);
	reset_once();
}

static void full_reset(void)
{
	bool was_up = test_bit(MT76_STATE_RUNNING, &dev.mphy.state);

	begin_full_reset();
	CK(!dev.recovery.restart);
	CK(dev.phy.wed_hold == was_up && phy5_7915.wed_hold == was_up);
}

/* ---- a chip that is lost ---- */

/* The first moment, before the work runs: nobody waits, and nothing is left that
 * could bring the interrupt line up again.
 */
static void lost_at_once(void)
{
	u32 shown = 0;

	CK(dev.mt76.mmio.lost && dev.recovery.restart && dev.reset_work.queued);
	CK(!dev.dump_work.queued && !wd->running && !W(0x204) && !W(0x028));
	CK(irq_masked[PORT_LINE]);
	/* the handler and the tasklet of another interrupt, and a late NAPI */
	mt7915_irq_handler(0, &dev);
	CK(dev.mt76.irq_tasklet.pending);
	run_tasklet();
	mt7915_irq_enable(&dev, 1);
	mtk_wed_device_irq_set_mask(wd, MASK);
	CK(!W(0x204) && !W(0x028));
	CK(mt76_mcu_send_msg(&dev.mt76, MCU_EXT_CMD(SET_RX_PATH), "", 1, true) == -EIO);
	CK(!mt76_rr(&dev, 0xd4208) && !shown);
}

/* What may still use the bus: the WED, or the chip by its own DMA */
static void wed_is_off(void)
{
	CK(!(W(0x208) & 5) && !(W(0x508) & 5) && !(W(0xa04) & 4) && !(M(0x204) & 4));
	CK(!(W(0x00c) & 0x505) && !W(0x204) && !W(0x524) && !W(0x028));
	CK(!W(0x570) && !(W(0x57c) & 0x1000) && !wd->running);
}

static void nobody_reaches_it(void)
{
	struct file f = { &dev.phy };
	struct seq_file s = { wd->hw };
	static char text[4096];
	u8 copy[10];
	int i;

	/* mt76: registers, a dump, the rings */
	mt76_wr(&dev, 0xd4208, 5);
	mt76_set(&dev, 0xd4208, 5);
	CK(!mt76_rr(&dev, 0xd4208));
	memset(copy, 0x5a, sizeof(copy));
	mt76_mmio_write_copy(&dev.mt76, 0x40, copy, sizeof(copy));
	mt76_mmio_read_copy(&dev.mt76, 0x40, copy, sizeof(copy));
	CK(!copy[0] && !copy[9]);
	memset(copy, 0x5a, sizeof(copy));
	mt7915_memcpy_fromio(&dev, copy, 0x40, 8);
	CK(!copy[0] && !copy[7]);
	for (i = 0; i < 2; i++)
		mt76_dma_kick_queue(&dev.mt76, i ? phy5.q_tx[0] : dev.mphy.q_tx[0]);
	mt76_dma_kick_queue(&dev.mt76, dev.mt76.q_mcu[MT_MCUQ_WM]);
	CK(mt76_dma_read_dma_idx(dev.mt76.q_mcu[MT_MCUQ_WM], 77) == 77);
	mt7915_irq_handler(0, &dev);
	run_tasklet();

	/* debugfs of both */
	for (i = 0; i < 9; i++) {
		char number[] = { '0' + i, 0 };

		CK(echo(number) == -EIO);
	}
	memset(text, 0, sizeof(text));
	mt7915_sys_recovery_get(&f, text, sizeof(text), NULL);
	CK(strstr(text, "The chip is lost (") && strstr(text, "SYS_RESET_COUNT"));
	/* a command */
	CK(mt7915_mcu_set_red(&dev, true) == -EIO);
	CK(allow(THE_WORDS) < 0 || echo("7") == -EIO);
	if (mtk_wed_device_active(wd)) {
		seq_len = 0;
		wed_txinfo_show(&s, NULL);
		CK(strstr(seq_text, "the WiFi chip is lost") && !strstr(seq_text, "\nchip "));
		CK(strstr(seq_text, "WED_PCIE_INT_CTRL"));
		/* the operations of the WED driver, one by one */
		wlan_w32(wd, wd->wlan.wpdma_mask, 0);
		CK(mtk_wed_device_tx_ring_setup(wd, 0, &C(0xd7300), true) == -EIO);
		CK(mtk_wed_device_txfree_ring_setup(wd, &C(0xd7410)) == -EIO);
		mtk_wed_device_dma_reset(wd);
		CK(mtk_wed_device_chip_reset(wd, false) == -EIO);
		CK(mtk_wed_device_chip_reset(wd, true) == -EIO);
		mtk_wed_device_start(wd, MASK);
		mtk_wed_device_irq_set_mask(wd, MASK);
		CK(!mtk_wed_device_wcid_flush(wd, 7));
		wed_is_off();
	}

	/* wifi up, wifi down, wifi up */
	wifi_up();
	CK(!up[0] && !up[1]);
	mt7915_stop(&hw5, false);
	mt7915_stop(&hw24, false);
	wifi_up();
	CK(!up[0] && !up[1]);
	CK(!test_bit(MT76_STATE_RUNNING, &dev.mphy.state) &&
	   !test_bit(MT76_STATE_RUNNING, &phy5.state));
	CK(settle() == 0);
}

/* All is done, once, and nothing has started again */
static void is_lost(int resets_before, const char *why)
{
	char text[128];
	int i, flushed;

	CK(resets == resets_before && !in_reset && !restarts && !want_restart);
	CK(!dev.reset_work.queued && !dev.dump_work.queued && dev.recovery.restart);
	CK(test_bit(MT76_RESET, &dev.mphy.state) && test_bit(MT76_MCU_RESET, &dev.mphy.state));
	wed_is_off();
	CK(irq_off[wd->irq] == 1);
	CK(irq_off[PORT_LINE] == 1 && irq_masked[PORT_LINE]);
	/* no bus mastering and no interrupt line, for both, and a mark that stays */
	CK((MAIN.command & 0x404) == 0x400 && (SECOND.command & 0x404) == 0x400);
	CK(MAIN.error_state == pci_channel_io_perm_failure &&
	   SECOND.error_state == pci_channel_io_perm_failure && !devices_held);
	/* the interfaces are down, userspace knows, and the log says it once */
	CK(!up[0] && !up[1] && closed == 2 && uevents == 1);
	snprintf(text, sizeof(text), "err WiFi is off until the router is restarted: %s", why);
	CK(logged("WiFi is off until the router is restarted") == 1 && logged(text) == 1);
	/* as an unload expects it */
	mt76_for_each_q_rx(&dev.mt76, i)
		CK(dev.mt76.napi[i].on);
	CK(dev.mt76.tx_napi.on && dev.mt76.worker_on);

	flushed = flushes;
	nobody_reaches_it();
	/* a second time: nothing to do */
	dev.reset_work.queued = true;
	reset_once();
	mt7915_reset(&dev);
	CK(uevents == 1 && closed == 2 && !dev.reset_work.queued);
}

/* The driver goes, and comes again: it must not start the chip */
static void unload_lost(void)
{
	long before = mem;
	int was = resets;

	unload();
	CK(irq_off[68] == 0 && mem < before && !hw_list[1]->wed_dev && !hw_list[1]->chip_lost);
	CK(!(W(0x57c) & 0x1000) && !(M(0x204) & 4));
	CK(resets == was && !(MAIN.command & 4) && !(SECOND.command & 4));
	/* for good, also without the driver */
	CK(irq_off[PORT_LINE] == 1 && irq_masked[PORT_LINE] && uevents == 1);
	CK(start_driver(true) == -ENODEV && !probes && resets == was);
	CK(start_driver(false) == -ENODEV && !probes && resets == was);
	CK((MAIN.command & 0x404) == 0x400 && irq_masked[PORT_LINE]);
	CK(logged("no WiFi until the router is restarted") == 1);
}

/* ---- the cases ---- */

static void small(void)
{
	int i;

	probe(true);
	works(true);
	done("the first start: rings, and packets on every way");

	small_reset();
	works(true);
	done("a small reset: the same rings as before, each packet arrives once");

	for (i = 0; i < 5; i++) {
		small_reset();
		if (i & 1)
			traffic(true);
	}
	works(true);
	done("five small resets, with and without packets between them");
}

/* What asks for a full reset, and gets a chip that is left alone */
static void crash_wm(void) { interrupt_of_firmware(MT_MCU_CMD_WM_WDT); }
static void crash_wa(void) { interrupt_of_firmware(MT_MCU_CMD_WA_WDT); }
static void no_answer(void)
{
	firmware = false;
	CK(mt76_mcu_send_msg(&dev.mt76, MCU_EXT_CMD(SET_RX_PATH), "", 1, true) < 0);
}
static void refused_command(void)
{
	int err = mt76_mcu_send_msg(&dev.mt76, MCU_EXT_CMD(SET_RX_PATH), "", 1, true);

	CK(err == -ESHUTDOWN || err == -EIO);
}
static void refused_in_small(void)
{
	meanwhile = refused_command;
	small_reset();
	meanwhile = NULL;
}
static void crash_in_small(void)
{
	meanwhile = crash_wm;
	small_reset();
	meanwhile = NULL;
}
/* a change to mt76 that knows nothing of the WED */
static void forgets(void)
{
	dev.recovery.restart = true;
	dev.reset_work.queued = true;
}
static void small_ends_early(void)
{
	static int n;

	l1_fails_at = 1 + n++ % 3;
	small_reset();
	l1_fails_at = 0;
}

static void lost(void)
{
	static const struct { void (*what)(void); const char *why, *text; } ways[] = {
		{ crash_wm, "a firmware crash", "the firmware crashes" },
		{ crash_wa, "a firmware crash", "the second processor crashes" },
		{ no_answer, "no answer to a command", "a command gets no answer" },
		{ refused_in_small, "a command was lost", "a command in the middle of a small reset" },
		{ crash_in_small, "a firmware crash", "a crash in the middle of a small reset" },
		{ small_ends_early, "a small reset did not end", "a small reset, first step" },
		{ small_ends_early, "a small reset did not end", "a small reset, second step" },
		{ small_ends_early, "a small reset did not end", "a small reset, third step" },
	};
	char text[128];
	int i, before;

	for (i = 0; i < ARRAY_SIZE(ways); i++) {
		probe(true);
		works(true);
		small_reset();
		works(true);
		before = resets;
		ways[i].what();
		lost_at_once();
		frames_freed = 0;
		CK(settle() == 1);
		is_lost(before, ways[i].why);
		CK(frames_freed == 1);
		unload_lost();
		snprintf(text, sizeof(text), "lost, no reset, nobody reaches the chip: %s",
			 ways[i].text);
		done(text);
	}

	probe(true);
	before = resets;
	forgets();
	/* the work queues itself once more, and has nothing to do then */
	CK(settle() == 2);
	is_lost(before, "a full reset was due");
	unload_lost();
	done("somebody asks for a full reset and forgets the WED");

	/* the switch is off, the words are wrong, too late, or used up */
	probe(true);
	before = resets;
	CK(echo("7") == -EOPNOTSUPP);
	CK(allow("1") == -EINVAL && allow("Y\n") == -EINVAL && allow("") == -EINVAL);
	CK(allow("one full reset with the WED attached\n") == -EINVAL);
	CK(allow(THE_WORDS "\n") == -EINVAL && allow(THE_WORDS "x") == -EINVAL);
	CK(allow(THE_WORDS THE_WORDS THE_WORDS) == -EINVAL);
	CK(echo("7") == -EOPNOTSUPP);
	CK(allow(THE_WORDS) == strlen(THE_WORDS));
	jiffies += 61 * HZ;
	CK(echo("7") == -EOPNOTSUPP && echo("7") == -EOPNOTSUPP);
	CK(settle() == 0 && resets == before);
	works(true);
	/* not a way to make a full reset out of a crash */
	CK(allow(THE_WORDS) == strlen(THE_WORDS));
	crash_wm();
	CK(settle() == 1);
	is_lost(before, "a firmware crash");
	unload_lost();
	done("7 is an error with a WED, and nothing happens. The switch is for one 7 only");

	/* lost and unloaded before the work has run: the end of the driver does it */
	probe(true);
	before = resets;
	crash_wm();
	unload();
	CK(resets == before && !(MAIN.command & 4) && !(SECOND.command & 4));
	CK(uevents == 1 && logged("a firmware crash with the WED attached") == 1);
	CK(start_driver(true) == -ENODEV && !probes);
	/* the firmware does not stop when the driver goes */
	probe(true);
	before = resets;
	stays_on = true;
	unload();
	stays_on = false;
	CK(resets == before && !(MAIN.command & 4) && !(SECOND.command & 4));
	CK(uevents == 1 && irq_masked[PORT_LINE]);
	CK(dev.mt76.mmio.lost && start_driver(true) == -ENODEV && !probes);
	done("lost while the driver goes: the chip is off the bus before memory is freed");

	/* The WED waits for the chip, forever. It must not be reset then, and what it can
	 * still write to is not freed.
	 */
	for (i = 0; i < 3; i++) {
		long base;
		int kept;

		probe(true);
		works(true);
		base = mem;
		before = resets;
		wed_stuck.reg = i ? 0x508 : 0x208;
		wed_stuck.bits = i == 2 ? BIT(3) : BIT(1);
		crash_wm();
		CK(settle() == 1);
		is_lost(before, "a firmware crash");
		CK(logged("the unit is still at work") == 1);
		parts = 0;
		unload();
		CK(!(parts & BIT(31)) && mem == base);
		wed_stuck.bits = 0;
		CK(start_driver(true) == -ENODEV && !probes);
		mem = 0;
		kept = logged("still busy, its memory stays reserved");
		(void)kept;
	}
	done("a WED that waits for the lost chip: no reset of it, its memory stays");
}

/* The other CPU sees the crash in the middle of something. From any access to a
 * register on, of the chip or of the WED, there must be none to the chip any more.
 */
static void in_the_middle(void)
{
	static const struct { int n; const char *name; } what[] = {
		{ 0, "a small reset" }, { 1, "wifi down and up" }, { 2, "packets" },
		{ 3, "an unload" }, { 4, "a trial of the full reset" }, { 5, "the debug files" },
		{ 6, "the start of the driver" },
	};
	struct file f = { &dev.phy };
	static char text[4096];
	int i, n, before, tries = 0;
	bool failed = false;

	for (i = 0; i < ARRAY_SIZE(what); i++) {
		for (n = 1; n < 20000; n++) {
			if (what[i].n == 6)
				restart_router();
			else
				probe(true);
			before = resets;
			if (what[i].n == 4)
				CK(allow(THE_WORDS) > 0);
			accesses = 0;
			lose_at = n;
			switch (what[i].n) {
			case 0:
				small_reset();
				break;
			case 1:
				wifi_down();
				wifi_up();
				break;
			case 2:
				cpu_sends(dev.mphy.q_tx[0], CPU0);
				mt76_dma_kick_queue(&dev.mt76, dev.mt76.q_mcu[MT_MCUQ_WM]);
				mt76_dma_read_dma_idx(dev.mt76.q_mcu[MT_MCUQ_WM], 0);
				tasklet_schedule(&dev.mt76.irq_tasklet);
				run_tasklet();
				break;
			case 3:
				unload();
				break;
			case 4:
				echo("7");
				break;
			case 5:
				mt7915_sys_recovery_get(&f, text, sizeof(text), NULL);
				mt7915_mcu_restore_red(&dev);
				break;
			case 6:
				starting = true;
				failed = !!start_driver(true);
				CK(probes == 1 && resets == before + 1);
				before++;
				break;
			}
			if (what[i].n != 3 && !(what[i].n == 6 && failed)) {
				CK(settle() < 10);
				if (dev.mt76.mmio.lost) {
					CK(resets <= before + (what[i].n == 4));
					wed_is_off();
					CK(!up[0] && !up[1] && uevents == 1);
					/* lost after mac80211 has got its restart */
					CK(!restarts || what[i].n == 4);
					nobody_reaches_it();
				}
				lose_at = 0;
				unload();
			}
			CK(!dev.mt76.mmio.lost ||
			   (!((MAIN.command | SECOND.command) & 4) && uevents == 1 &&
			    irq_masked[PORT_LINE] && start_driver(true) == -ENODEV));
			lose_at = 0;
			tries++;
			if (!dev.mt76.mmio.lost || case_failures)
				break;
		}
		CK(n < 20000);
		if (case_failures)
			printf("    %s, access %d\n", what[i].name, n);
	}
	CK(tries > 1000);
	done("lost at any single access to a register, in seven situations: no further one");
}

/* The end of the first start. Without an answer there is no second one, because that
 * would be a reset of the chip that does not answer.
 */
static void first_start(void)
{
	int before;

	restart_router();
	before = resets;
	fw_fails = 1;
	CK(!start_driver(true) && probes == 2 && !mtk_wed_device_active(wd));
	CK(resets == before + 2 && logged("trying without") == 1);
	works(false);
	small_reset();
	works(false);
	unload();
	done("a first start that fails while the chip answers: once more without the WED");

	restart_router();
	before = resets;
	silent_load = true;
	CK(start_driver(true) == -ETIMEDOUT && probes == 1 && resets == before + 1);
	silent_load = false;
	CK(!((MAIN.command | SECOND.command) & 4) && !logged("trying without"));
	CK(!(W(0x208) & 5) && !(W(0x57c) & 0x1000) && !dev.reset_work.queued);
	CK((MAIN.command & 0x400) && (SECOND.command & 0x400) && irq_masked[PORT_LINE]);
	/* else the service would switch the WED on again at the next start */
	CK(uevents == 1);
	CK(logged("WiFi is off until the router is restarted: no answer to a command with") == 1);
	CK(start_driver(true) == -ENODEV && !probes);
	done("a first start without an answer: no second one, off the bus, userspace knows");

	/* lost in the last steps, where the driver does not look for errors */
	probe(true);
	mt7915_set_hw_init_done(&dev, false);
	before = resets;
	firmware = false;
	mt76_mcu_send_msg(&dev.mt76, MCU_EXT_CMD(SET_RX_PATH), "", 1, true);
	CK(dev.mt76.mmio.lost && !dev.reset_work.queued);
	mt7915_set_hw_init_done(&dev, true);
	CK(settle() == 1);
	is_lost(before, "no answer to a command");
	unload_lost();
	done("lost in the last steps of the start");

	/* another chip of the same kind, without a WED, keeps its second function */
	restart_router();
	hifs[0].used = true;
	CK(!start_driver(true));
	CK((SECOND.command & 0x404) == 4);
	crash_wm();
	settle();
	CK(!(MAIN.command & 4) && (SECOND.command & 0x404) == 4);
	hifs[0].used = false;
	SECOND.command &= ~4;
	unload();
	done("the second function of another chip stays as it is");
}

/* Only for a trial, and asked for each time */
static void full(void)
{
	int before, i;

	restarts = marked = 0;
	before = resets;
	full_reset();
	CK(resets == before + 1 && runs == 2 && restarts == 2);
	CK(marked == 2 && !strcmp(marks[0], "WED trial: chip reset") &&
	   !strcmp(marks[1], "WED trial: firmware load"));
	forget_end();
	CK(settle() == 1);
	works(true);
	CK(echo("7") == -EOPNOTSUPP && !dev.recovery.wed_trial);
	done("a trial of the full reset: the WED is quiet before it, works after it, once");

	for (i = 0; i < 3; i++) {
		full_reset();
		settle();
		works(true);
		small_reset();
	}
	works(true);
	done("trials of the full reset and small resets in turn");
}

/* The made-up firmware forgets the marks of RED in every reset. mt76 has to send them
 * again after a small one, and when a band starts, each of them.
 */
static void red(void)
{
	int i;

	works(true);
	small_reset();
	has_marks();
	full_reset();
	mac80211();
	has_marks();
	want_restart = false;
	for (i = 0; i < 2; i++) {
		mt7915_stop(hws[i], false);
		wa_begins();
		CK(!mt7915_start(hws[i]));
		has_marks();
	}
	small_reset();
	works(true);
	done("the marks of RED: again after every reset and with each band that starts");
}

/* The parts of the WED that do not stop get a reset instead of new indices */
static void small_errors(void)
{
	static const struct { bool in_wdma; u16 reg; u32 bits, parts; } busy[] = {
		{ false, 0x208, BIT(1), BIT(12) },
		{ false, 0x508, BIT(1), BIT(8) | BIT(9) | BIT(11) },
		{ false, 0x508, BIT(3), BIT(8) | BIT(9) | BIT(11) },
		{ false, 0xa04, BIT(3), BIT(17) | BIT(19) },
		{ true, 0x204, BIT(3), BIT(17) | BIT(19) },
	};
	int i;

	for (i = 0; i < ARRAY_SIZE(busy); i++) {
		if (busy[i].in_wdma)
			wdma_stuck.bits = busy[i].bits;
		else
			wed_stuck.bits = busy[i].bits;
		wdma_stuck.reg = wed_stuck.reg = busy[i].reg;
		small_reset();
		CK((parts & (BIT(4) | BIT(0) | busy[i].parts)) ==
		   (BIT(4) | BIT(0) | busy[i].parts));
		/* the WDMA may still write there */
		CK(!busy[i].in_wdma || wd->rx_wdma[1].desc[5].buf0 == 0x5a5a5a5a);
		CK(wd->running == !busy[i].in_wdma);
		wdma_stuck.bits = wed_stuck.bits = 0;
		small_reset();
		works(true);
		if (case_failures)
			printf("    register %03x, bit %08x\n", busy[i].reg, busy[i].bits);
	}
	done("a small reset with a part of the WED that does not stop");
}

/* A trial has one round. Without firmware the driver of 2026-12-27 went on forever: ten
 * rounds, then mac80211, whose first command asked for the next ten.
 */
static void errors(void)
{
	static const struct { u16 reg; u32 bits; } busy[] = {
		{ 0x208, BIT(1) }, { 0x508, BIT(1) }, { 0x508, BIT(3) },
		{ 0xa04, BIT(3) }, { 0x00c, BIT(1) }, { 0x00c, BIT(3) },
	};
	int i, before;

	unload();
	probe(true);
	for (i = 0; i < 2; i++) {
		before = resets;
		if (i)
			silent_load = true;
		else
			fw_fails = 1;
		begin_full_reset();
		CK(settle() < 3);
		CK(resets == before + 1);
		is_lost(before + 1, i ? "no answer to a command" : "a full reset failed");
		CK(!logged("chip full reset failed"));
		unload_lost();
		silent_load = false;
		probe(true);
	}
	done("a trial without firmware: one round, no restart of mac80211, no loop");

	before = resets;
	lose_at_the_end = true;
	begin_full_reset();
	CK(settle() < 3 && !lose_at_the_end);
	is_lost(before + 1, "the test");
	unload_lost();
	probe(true);
	done("a trial, and the chip is lost just before mac80211 gets its restart");

	for (i = 0; i < ARRAY_SIZE(busy); i++) {
		before = resets;
		wed_stuck.reg = busy[i].reg;
		wed_stuck.bits = busy[i].bits;
		begin_full_reset();
		CK(settle() < 3 && !marked);
		is_lost(before, "a full reset failed");
		wed_stuck.bits = 0;
		unload_lost();
		mem = 0;
		probe(true);
	}
	done("a trial with a WED that does not become idle: the chip is not reset");

	offload_ret = 1;
	full_reset();
	settle();
	CK(!wd->running);
	offload_ret = 0;
	small_reset();
	restarts = marked = 0;
	works(true);
	done("tokens of the WED still in use: no flows until the next reset");
}

/* A WED whose driver does not have the new operations, on other SoCs: as before */
static void other_wed(void)
{
	struct mtk_wed_ops ops = *wd->ops;
	const struct mtk_wed_ops *ours = wd->ops;
	int before = resets;

	ops.chip_lost = NULL;
	ops.mark = NULL;
	wd->ops = &ops;
	CK(!mt7915_wed_no_reset(&dev));
	fw_fails = 2;
	crash_wm();
	CK(dev.dump_work.queued && !dev.mt76.mmio.lost);
	reset_once();
	CK(restarts == 2 && !dev.mt76.mmio.lost && resets == before + 3 && !marked);
	wd->ops = ours;
	settle();
	CK(!closed && !uevents);
	unload();
	/* nor does its start change: the mask of the chip, and the second function */
	restart_router();
	mtk_soc_wed_ops = &ops;
	CK(!start_driver(true) && (SECOND.command & 0x404) == 4 && mask_by_mt76);
	unload();
	mtk_soc_wed_ops = ours;
	restart_router();
	CK(!start_driver(true) && (SECOND.command & 0x404) == 0x404 && !mask_by_mt76);
	unload();
	done("a WED driver without the new operations: a full reset as before");
}

static void without(void)
{
	static void (*const ways[])(void) = { crash_wm, crash_wa, no_answer, refused_in_small,
		small_ends_early, small_ends_early, small_ends_early };
	u32 before[0xb00 / 4];
	int i;

	memcpy(before, wed[1], sizeof(before));
	resets = 0;
	probe(false);
	works(false);
	small_reset();
	works(false);
	full_reset();
	CK(runs == 2);
	CK(settle() == 1);
	works(false);
	CK(restarts == 2 && resets == 2);
	CK(!memcmp(before, wed[1], sizeof(before)));
	done("the same resets without a WED: not one of its registers is written");

	for (i = 0; i < ARRAY_SIZE(ways); i++) {
		resets = 0;
		ways[i]();
		CK(dev.reset_work.queued || dev.dump_work.queued);
		CK(settle() < 10 && resets == 1);
		works(false);
	}
	/* 23 times without firmware: it tries again by itself, as it always did */
	resets = 0;
	fw_fails = 23;
	CK(echo("7") == 1);
	/* mac80211 closes the bands in between, and hostapd opens them again */
	for (i = 0; i < 4; i++) {
		CK(settle() < 10);
		wifi_up();
	}
	CK(resets == 24);
	works(false);
	CK(!logged("until the router is restarted") && !marked);
	unload();
	CK(!memcmp(before, wed[1], sizeof(before)));
	done("without a WED every full reset is as before, and it is tried until it works");
}

int main(int argc, char **argv)
{
	setvbuf(stdout, NULL, _IONBF, 0);
	chip_size = 0x100000 + sizeof(far);
	chip = calloc(1, chip_size);
	CK(!the_driver->probe(&pd[0]) && !the_driver->probe(&pd[1]));
	window_of_chip = chip;
	small();
	full();
	red();
	small_errors();
	errors();
	other_wed();
	puts("# the chip does not hear that its interrupt is switched off");
	chip_is_deaf = true;
	probe(true);
	errors();
	unload();
	lost();
	in_the_middle();
	first_start();
	chip_is_deaf = false;
	puts("# the line of the PCIe port stays on");
	line_stays_on = true;
	probe(true);
	errors();
	unload();
	lost();
	in_the_middle();
	first_start();
	line_stays_on = false;
	puts("# both do what they are told");
	without();
	if (argc > 1) {
		probe(true);
		works(true);
		puts("--- a small reset");
		log_only = verbose = true;
		small_reset();
		puts("--- a trial of the full reset");
		full_reset();
		settle();
		puts("--- a firmware crash");
		crash_wm();
		settle();
		puts("--- the driver goes and comes");
		unload();
		start_driver(true);
	}
	return !!failures;
}
