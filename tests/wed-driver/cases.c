// SPDX-License-Identifier: GPL-2.0-only
/*
 * airoha_wed.c against made-up registers of both WEDs, their WDMAs and the WiFi
 * chip. The values in started() and buffers() are the ones that we want in the
 * hardware. Most were read in the machine code of the stock firmware, see the
 * text of patch 0023 for those that differ.
 */
#include "hw.h"

void coherent(u32 phys, void *v, size_t s)
{
}

/* where the WiFi driver has the packets of the CPU */
static const u32 cpu_ring[2] = { 0x8a000000, 0x8b000000 };

/* CPU -> WED. mt76 does this after the setup when it starts, and before it in a
 * reset (mt76_dma_alloc_queue(), mt76_dma_reset_tx_queue()). reset.c has the real
 * functions.
 */
static void cpu_rings(void)
{
	int i;

	for (i = 0; i < 2; i++) {
		D.ops->reg_write(&D, 0x308 + i * 16, 0);
		D.ops->reg_write(&D, 0x30c + i * 16, 0);
		D.ops->reg_write(&D, 0x304 + i * 16, 2048);
		D.ops->reg_write(&D, 0x300 + i * 16, cpu_ring[i]);
	}
}

static void start(bool reset)
{
	int i;

	if (reset)
		cpu_rings();
	for (i = 0; i < 2; i++) {
		CK(!D.ops->tx_ring_setup(&D, i, &C(0xd7300 + i * 16), reset));
		CK(D.tx_ring[i].reg_base == 0x300 + i * 16);
	}
	if (!reset)
		cpu_rings();
	C(0xd7410) = 0xabc000;
	C(0xd7414) = 512;
	C(0xd7418) = 511;
	CK(!D.ops->txfree_ring_setup(&D, &C(0xd7410)));
	D.ops->start(&D, MASK);
}

/* The lines of the two PCIe ports: the one of the chip is off for the interrupt
 * controller too, or it is on. The other one is not ours.
 */
static bool port_line(bool on)
{
	return irq_off[40] == !on && irq_masked[40] == !on && !irq_off[39] && !irq_masked[39];
}

/* runs, and lets flows in */
static void started(void)
{
	int i;

	CK(port_line(true));
	CK(D.running);
	CK(W(0x00c) == 0x00000505);
	CK(W(0x028) == 0x006f0013);
	CK(W(0x080) == 0x00080020);
	CK(W(0x084) == D.tx_buf_ring.desc_phys);
	CK(W(0x088) == 0x1fff1000);
	CK(W(0x08c) == 1900);
	CK(W(0x0a0) == 0x007f0001);
	CK(W(0x204) == MASK);
	CK(W(0x208) == 0x00000005);
	CK(W(0x20c) == 0);
	CK(W(0x210) == 0);
	CK(W(0x504) == 0x00000032);
	CK(W(0x508) == 0x00000005);
	CK(W(0x518) == 0x80000000);
	CK(W(0x520) == 0x00200000);
	CK(W(0x524) == MASK);
	CK(W(0x560) == 0x1fa92000);
	CK(W(0x564) == 0x04200424);
	CK(W(0x570) == 0x00010000);
	CK(W(0x57c) == 0x00001000);
	CK(W(0x580) == 0x220d7000);
	CK(W(0x584) == 0x02040200);
	CK(W(0x588) == 0x04000300);
	CK(W(0xa04) == 0x00210024);
	CK(W(0xa28) == 0x00030000);
	CK(W(0xa2c) == 0);
	CK(W(0xaa0) == 0x1fa00000);
	CK(W(0xaa4) == 0x66046620);
	CK(W(0xaa8) == 0x65006400);
	CK(M(0x204) == 0x1c000004);
	CK(M(0x228) == 0x00030000);
	CK(M(0x254) == 0x00030000);
	CK(C(0xd7204) == MASK);

	for (i = 0; i < 2; i++) {
		u32 tx = D.tx_ring[i].desc_phys, rx = D.rx_wdma[i].desc_phys;
		u32 o = i * 16;

		CK(W(0x300 + o) == cpu_ring[i] && W(0x304 + o) == 2048);
		CK(W(0x600 + o) == tx && W(0x604 + o) == 2048);
		CK(C(0xd7300 + o) == tx && C(0xd7304 + o) == 2048);
		CK(W(0x900 + o) == rx && W(0x904 + o) == 1024);
		CK(M(0x100 + o) == rx && M(0x104 + o) == 1024);
		CK(M(0x108 + o) == 0);
	}
	CK(!irq_off[D.irq]);
	CK(W(0x410) == 0xabc000 && W(0x414) == 512 && W(0x418) == 511);
	CK(W(0x710) == 0xabc000 && W(0x714) == 512 && W(0x718) == 511);
}

/* Each of the 4096 buffers: the descriptor for the WiFi chip in front, with its
 * token, and room for 1900 bytes behind it. The control word is the one of the
 * stock firmware, bit 14 and length 1900, but for the 76 bytes in front.
 */
static void buffers(void)
{
	int i;

	CK(D.tx_buf_ring.size == 4096);
	for (i = 0; i < 4096 && !case_failures; i++) {
		struct mtk_wdma_desc *d = &D.tx_buf_ring.desc[i];
		struct mtk_wed_buf *b = &D.tx_buf_ring.pages[i / 2];
		u32 start = b->phy_addr + (i & 1) * 2048;

		if (d->ctrl != 0x004c476c)
			printf("    buffer %d: control word %08x\n", i, d->ctrl);
		CK(d->ctrl == 0x004c476c);
		CK(d->buf0 == start && d->buf1 == start + 76 && !d->info);
		CK(FIELD_GET(GENMASK(13, 0), d->ctrl) == W(0x08c) || !D.running);
		/* nothing is written behind the buffer */
		CK(76 + FIELD_GET(GENMASK(13, 0), d->ctrl) <= 2048);
		CK(*(u32 *)(((struct page *)b->p)->v + (i & 1) * 2048) ==
		   4096 + i);
	}
}

/* ---- the cases ---- */

static void probe(void)
{
	int i;

	pd[1].res[0].end++;
	CK(the_driver->probe(&pd[1]) == -EINVAL);
	pd[1].res[0].end--;
	pd[1].res[1].start = 0x1fa06000;
	CK(the_driver->probe(&pd[1]) == -EINVAL);
	pd[1].res[1].start = 0x1fa06400;
	ppe_ret = NULL;
	CK(the_driver->probe(&pd[1]) == -ENODEV);
	ppe_ret = (void *)-517L;
	CK(the_driver->probe(&pd[1]) == -517);
	ppe_ret = &ppe;
	CK(!mtk_soc_wed_ops && !hw_list[1] && !ppe_refs);
	CK(attach(1) == -ENODEV && !D.ops);
	done("wrong addresses or no PPE: no WED, nothing is left");

	CK(!the_driver->probe(&pd[0]) && !the_driver->probe(&pd[1]));
	CK(the_driver->probe(&pd[1]) == -EBUSY && ppe_refs == 2);
	for (i = 0; i < 0xb00 / 4; i++)
		CK(!wed[0][i] && !wed[1][i]);
	CK(bus_timeout_reads == 2 && !mapped && bus_timeout == 0x10000000);
	CK(logged("bus timeout 1fb00060 is 10000000, only read") == 2);
	done("the probe writes no register, and reads the bus timeout once");
}

static void attach_errors(void)
{
	int i;

	dead = true;
	CK(attach(1) == -ENODEV && !D.ops && !mod_refs && !hw_lock.l &&
	   !rcu_held);
	dead = false;
	done("registers that do not answer: WiFi without the WED");

	wdma_stuck.reg = 0x204, wdma_stuck.bits = BIT(3);
	CK(attach(1) && !D.ops && !mod_refs && !hw_list[1]->wed_dev &&
	   !hw_lock.l);
	wdma_stuck.bits = 0;
	done("a WDMA that does not stop: WiFi without the WED");

	mem = 0;
	for (i = 0; i < 2060; i = i < 6 ? i + 1 : i + 411) {
		fail_after = i;
		CK(attach(1) == -ENOMEM && !D.ops && !mod_refs && !mem &&
		   !hw_list[1]->wed_dev && !hw_lock.l);
	}
	fail_after = -1;
	done("out of memory: all of it is given back");

	for (i = 0; i < 2; i++) {
		host[1].irq = i ? 0 : -ENXIO;
		forget_log();
		CK(attach(1) == -ENODEV && !D.ops && !mod_refs && !hw_list[1]->wed_dev &&
		   !hw_lock.l && logged("no interrupt line of the PCIe port") == 1);
	}
	host[1].irq = 40;
	done("the interrupt line of the PCIe port is not known: WiFi without the WED");

	fill(1);
	D.wlan.bus_type = MTK_WED_BUS_AXI;
	CK(mtk_wed_device_attach(&D) && !mod_refs && !rcu_held);
	done("a chip that is not on PCIe is refused");
}

static void run(void)
{
	struct mtk_wed_device busy;
	long before;
	int i;

	CK(!attach(1));
	CK(D.irq == 68 && D.wdma_idx == 1 && D.version == 1 && mod_refs == 1);
	busy = D;
	CK(attach(1) == -ENODEV);
	D = busy;
	done("one chip for each WED");

	start(false);
	started();
	for (i = 0; i < 0xb00 / 4; i++)
		CK(!wed[0][i]);
	done("start: the registers, and none of the other WED");
	buffers();
	done("the control word of every packet buffer as stock writes it");
	before = mem;

	W(0x200) = 0x40023;
	W(0x020) = 0x000c0102;
	said = 0;
	CK(D.ops->irq_get(&D, 0x00040003) == 0x00040003);
	CK(W(0x200) == 0x20 && !W(0x020) && said == 1);
	W(0x020) = 0x00040002;
	D.ops->irq_get(&D, 0);
	CK(said == 1);
	for (i = 0; i < 32; i++)
		CK(hw_list[1]->ext_count[i] ==
		   (i == 1 || i == 18 ? 2 : i == 8 || i == 19));
	D.ops->irq_set_mask(&D, 0);
	CK(!W(0x204) && !W(0x028));
	D.ops->irq_set_mask(&D, 5);
	CK(W(0x204) == 5 && W(0x028) == 0x006f0013);
	done("interrupts, and each status bit has its own count");

	flushes = 0;
	D.ops->stop(&D);
	CK(!D.running && flushes == 1 && last_idx == 1);
	CK(!(M(0x204) & 4) && !(W(0x208) & 5) && !(W(0x508) & 5));
	CK(!(W(0xa04) & 4) && !W(0x028));
	CK(C(0xd7204) == MASK && W(0x524) == MASK && W(0x204) == 5 &&
	   (W(0x00c) & 1));
	done("stop: flows out, DMA off, the firmware can still be heard");

	D.ops->reset_dma(&D);
	CK(!W(0x418) && !(W(0x00c) & 0x500) && !D.init_done);
	start(true);
	started();
	buffers();
	CK(mem == before);
	done("a small recovery: the same registers and buffers as before");

	wed_stuck.reg = 0xa04, wed_stuck.bits = BIT(3);
	D.ops->reset_dma(&D);
	wed_stuck.bits = 0;
	start(true);
	started();
	done("a recovery with a WED that does not stop");
}

static void no_flows(void)
{
	flush_ret = -ETIMEDOUT;
	D.ops->stop(&D);
	D.ops->reset_dma(&D);
	start(true);
	CK(!D.running && !(M(0x204) & 4) && W(0x208) == 5 && W(0x508) == 5);
	flush_ret = 0;
	D.ops->reset_dma(&D);
	start(true);
	started();
	done("no flows while old ones may be left, WiFi goes on");

	offload_ret = 1;
	D.ops->reset_dma(&D);
	start(true);
	CK(!D.running && !(M(0x204) & 4) && W(0x208) == 5);
	offload_ret = 0;
	done("no flows while the CPU has tokens of the WED");

	wdma_stuck.bits = BIT(3);
	D.ops->reset_dma(&D);
	start(true);
	CK(!D.running && !(M(0x204) & 4) && W(0x208) == 5);
	wdma_stuck.bits = 0;
	done("no flows while the WDMA is busy");

	CK(!mtk_wed_device_wcid_flush(&D, 7));
	done("the flows of one client");
}

/* What may use the chip, or a buffer in its name. All of it has to be off. */
static bool quiet(void)
{
	return !(W(0x208) & 5) && !(W(0x508) & 5) && !(W(0xa04) & 4) &&
	       !(W(0x00c) & 0x505) && !W(0x204) && !W(0x524) && !W(0x028) &&
	       !W(0x570) && !(W(0x57c) & 0x1000) && !W(0x504) && !W(0xa28) &&
	       !(M(0x204) & 4) && !M(0x228) && !M(0x254) && !D.running;
}

/* the steps of the WiFi driver in a full reset. The real ones are in reset.c */
static void chip_reset(void)
{
	static const struct { u16 reg; u32 bits; } busy[] = {
		{ 0x208, BIT(1) }, { 0x208, BIT(3) }, { 0x508, BIT(1) },
		{ 0x508, BIT(3) }, { 0xa04, BIT(3) }, { 0x00c, BIT(1) },
		{ 0x00c, BIT(3) }, { 0x00c, BIT(9) }, { 0x00c, BIT(11) },
	};
	struct seq_file s = { hw_list[1] };
	u32 *none = chip;
	char text[16];
	int i, before;

	flushes = 0;
	CK(!mtk_wed_device_chip_reset(&D, false));
	CK(quiet() && irq_off[68] == 1 && flushes && !C(0xd7204));
	CK(port_line(false));
	/* a tasklet of mt76 that comes late, and somebody who reads txinfo */
	D.ops->irq_set_mask(&D, MASK);
	CK(quiet());
	chip = NULL;
	wed_txinfo_show(&s, NULL);
	chip = none;
	CK(!strcmp(seq_text, "full reset of the WiFi chip\n"));
	seq_len = 0;
	D.ops->reset_dma(&D);
	CK(!(W(0x00c) & 0x505) && !(M(0x204) & 4) && irq_off[68] == 1);
	start(true);
	CK(!irq_off[68] && !D.running && !(M(0x204) & 4) && !(W(0xa04) & 4));
	CK(port_line(true));
	CK(W(0x208) == 5 && W(0x508) == 5 && W(0x204) == MASK);
	CK(!mtk_wed_device_chip_reset(&D, true));
	started();
	buffers();
	done("a full reset: all is off before it, no flows until the chip is back");

	for (i = 0; i < ARRAY_SIZE(busy); i++) {
		wed_stuck.reg = busy[i].reg;
		wed_stuck.bits = busy[i].bits;
		before = irq_off[68];
		CK(mtk_wed_device_chip_reset(&D, false));
		CK(irq_off[68] == 1);
		/* what is at work, without a look at the chip */
		seq_len = 0;
		chip = NULL;
		wed_txinfo_show(&s, NULL);
		chip = none;
		snprintf(text, sizeof(text), "%08x", W(busy[i].reg) | busy[i].bits);
		CK(strstr(seq_text, "still at work, so the WiFi chip was not reset\n") ==
		   seq_text);
		CK(strstr(seq_text, text) && strstr(seq_text, "WDMA_GLO_CFG") &&
		   strstr(seq_text, "WED to chip") && !strstr(seq_text, "\nchip "));
		if (case_failures)
			printf("    register %03x, bit %08x\n", busy[i].reg, busy[i].bits);
	}
	wed_stuck.bits = 0;
	wdma_stuck.bits = BIT(3);
	CK(mtk_wed_device_chip_reset(&D, false));
	wdma_stuck.bits = 0;
	done("a unit that does not become idle: an error, no interrupts, and txinfo");

	/* the next try: txinfo is short again, and long when all is well */
	CK(!mtk_wed_device_chip_reset(&D, false));
	seq_len = 0;
	chip = NULL;
	wed_txinfo_show(&s, NULL);
	chip = none;
	CK(!strcmp(seq_text, "full reset of the WiFi chip\n"));
	D.ops->reset_dma(&D);
	start(true);
	seq_len = 0;
	wed_txinfo_show(&s, NULL);
	CK(!strncmp(seq_text, "wdma 1", 6) && strstr(seq_text, "\nchip "));
	seq_len = 0;
	/* the firmware is not loaded, once more from the start */
	CK(!mtk_wed_device_chip_reset(&D, false) && quiet());
	D.ops->reset_dma(&D);
	start(true);
	flush_ret = -ETIMEDOUT;
	CK(mtk_wed_device_chip_reset(&D, true) == 0);
	CK(D.running);
	/* flows that did not go out before */
	CK(!mtk_wed_device_chip_reset(&D, false));
	D.ops->reset_dma(&D);
	start(true);
	CK(mtk_wed_device_chip_reset(&D, true) && !D.running && !(M(0x204) & 4));
	flush_ret = 0;
	CK(!mtk_wed_device_chip_reset(&D, true));
	started();
	done("a second try, and old flows that may be left");
}

static void router_restarts(void)
{
	the_driver->remove(&pd[1]);
	irq_off[40] = 0;
	irq_unlazy[40] = irq_masked[40] = *param_chip_lost = false;
	CK(!the_driver->probe(&pd[1]));
}

/* The chip does not answer any more. Nothing in here may touch it, so there is none
 * from "lost" on: an access to it ends the test.
 */
static void chip_lost(void)
{
	static const struct { u16 reg; u32 bits; } busy[] = {
		{ 0, 0 }, { 0x208, BIT(1) }, { 0x508, BIT(3) }, { 0xa04, BIT(3) },
		{ 0x00c, BIT(9) },
	};
	struct seq_file s = { hw_list[1] };
	u32 *there = chip, buffers_at;
	int i, j;

	for (i = 0; i < ARRAY_SIZE(busy); i++) {
		bool stuck = busy[i].bits;

		started();
		CK(!*param_chip_lost);
		s.private = hw_list[1];
		buffers_at = W(0x084);
		/* when "running" is true again only by a mistake */
		flushes = 0;
		forget_log();
		chip = NULL;
		wed_stuck.reg = busy[i].reg;
		wed_stuck.bits = busy[i].bits;

		/* in an interrupt: at once, and it waits for nothing */
		mtk_wed_device_chip_lost(&D, false);
		CK(!D.running && !W(0x204) && !W(0x028) && !flushes && !irq_off[68]);
		CK(port_line(false) && *param_chip_lost);
		D.ops->irq_set_mask(&D, MASK);
		CK(!W(0x204) && !W(0x028));

		/* the rest, and then once more */
		for (j = 0; j < 2; j++) {
			mtk_wed_device_chip_lost(&D, true);
			CK(!(W(0x208) & 5) && !(W(0x508) & 5) && !(W(0xa04) & 4));
			CK(!(W(0x00c) & 0x505) && !W(0x204) && !W(0x028) && !W(0x570));
			CK(!(W(0x57c) & 0x1000) && !(M(0x204) & 4) && !D.running);
			CK(irq_off[68] == 1 && flushes && port_line(false));
			/* no reset of the unit */
			CK(W(0x084) == buffers_at && buffers_at);
		}
		CK(logged("the WiFi chip is lost: no flows any more, the unit is off") ==
		   (stuck ? 0 : 2));
		CK(logged("the unit is still at work") == (stuck ? 2 : 0));

		/* nothing starts it again */
		CK(mtk_wed_device_chip_reset(&D, false) == -EIO);
		CK(mtk_wed_device_chip_reset(&D, true) == -EIO);
		CK(D.ops->tx_ring_setup(&D, 0, &there[0xd7300 / 4], true) == -EIO);
		CK(D.ops->txfree_ring_setup(&D, &there[0xd7410 / 4]) == -EIO);
		D.ops->reset_dma(&D);
		D.ops->start(&D, MASK);
		D.ops->irq_set_mask(&D, MASK);
		mtk_wed_device_wcid_flush(&D, 7);
		CK(!(W(0x208) & 5) && !(W(0x508) & 5) && !(M(0x204) & 4));
		CK(!(W(0x00c) & 0x505) && !W(0x204) && !W(0x028) && !W(0x570));
		CK(!(W(0x57c) & 0x1000) && !D.running && irq_off[68] == 1);

		seq_len = 0;
		wed_txinfo_show(&s, NULL);
		CK(strstr(seq_text, "the WiFi chip is lost, only registers of the unit\n") ==
		   seq_text);
		CK(strstr(seq_text, "WDMA_GLO_CFG") && !strstr(seq_text, "\nchip "));
		CK(!!strstr(seq_text, "still at work") == stuck);

		/* The end. A unit that still waits for the chip is not reset, and what
		 * it could write to stays reserved.
		 */
		mtk_wed_device_detach(&D);
		CK(!(W(0x57c) & 0x1000) && !W(0x570) && !irq_off[68]);
		CK(port_line(false) && *param_chip_lost);
		CK(!!W(0x084) == stuck && !!mem == stuck);
		CK(logged("its memory stays reserved") == stuck);
		if (case_failures)
			printf("    register %03x, bit %08x\n", busy[i].reg, busy[i].bits);
		mem = 0;
		wed_stuck.bits = 0;
		seq_len = 0;

		/* The line of the port does not come back, so there is no WED at this
		 * port. The unit itself is fine after a restart of the router.
		 */
		chip = there;
		CK(attach(1) == -ENODEV && !D.ops && !mod_refs && !hw_lock.l);
		CK(port_line(false) && logged("a chip was lost at this port") == 1);
		router_restarts();
		CK(!attach(1));
		start(false);
	}
	started();
	done("the chip is lost: all is off, and no access to it until detach");

	/* old flows are left, and nobody is told that they are not */
	flush_ret = -ETIMEDOUT;
	forget_log();
	mtk_wed_device_chip_lost(&D, true);
	CK(logged("flows are left in hardware") == 1 && !(M(0x204) & 4));
	flush_ret = 0;
	mtk_wed_device_detach(&D);
	router_restarts();
	CK(!attach(1));
	start(false);
	started();
	done("the chip is lost and flows do not go out");

	marked = 0;
	mtk_wed_device_mark(&D, "a step");
	CK(marked == 1 && !strcmp(marks[0], "a step"));
	started();
	done("a mark for the last panic, and no register");
}

/* Two interfaces of the WiFi share a block. A firewall reload binds the new
 * table before it unbinds the old one, and nobody ends the flows of the old one.
 */
static void unbind(void)
{
	struct flow_block_offload f = {
		.command = FLOW_BLOCK_BIND,
		.binder_type = FLOW_BLOCK_BINDER_TYPE_CLSACT_INGRESS,
	};
	struct net_device nd;

	CK(!D.ops->setup_tc(&D, &nd, TC_SETUP_FT, &f) && the_cb);
	CK(!D.ops->setup_tc(&D, &nd, TC_SETUP_FT, &f));
	f.command = FLOW_BLOCK_UNBIND;
	CK(!D.ops->setup_tc(&D, &nd, TC_SETUP_FT, &f) && the_cb && !unbinds);
	CK(!D.ops->setup_tc(&D, &nd, TC_SETUP_FT, &f) && !the_cb);
#ifdef FLOW_UNBIND
	CK(unbinds == 1);
#endif
	CK(D.ops->setup_tc(&D, &nd, TC_SETUP_FT, &f) == -ENOENT);
	done("a flow table that goes away takes its flows out");
}

static void gone(void)
{
	mtk_wed_device_detach(&D);
	CK(!D.ops && !mod_refs && !mem && !hw_list[1]->wed_dev && !C(0xd7204));
	CK(!attach(1));
	/* in the middle of a full reset */
	start(false);
	CK(!mtk_wed_device_chip_reset(&D, false) && irq_off[68] == 1);
	mtk_wed_device_detach(&D);
	CK(!irq_off[68] && !mem && port_line(true));
	CK(!attach(1));
	start(false);
	started();
	mtk_wed_device_detach(&D);
	CK(!attach(0) && D.wdma_idx == 0 && D.irq == 67);
	the_driver->remove(&pd[1]);
	CK(mtk_soc_wed_ops && hw_list[0] && hw_list[0]->wed_dev == &D &&
	   !hw_list[1] && ppe_refs == 1);
	mtk_wed_device_detach(&D);
	CK(attach(1) == -ENODEV);
	the_driver->remove(&pd[0]);
	CK(!mtk_soc_wed_ops && !ppe_refs);
	done("detach and remove, each WED for itself");
}

int main(int argc, char **argv)
{
	struct seq_file s;

	setvbuf(stdout, NULL, _IONBF, 0);
	chip = calloc(1, 0x100000);

	probe();
	attach_errors();
	verbose = argc > 1;
	run();
	no_flows();
	chip_reset();
	if (verbose) {
		verbose = false;
		s.private = hw_list[1];
		wed_txinfo_show(&s, NULL);
		puts(seq_text);
	}
	chip_lost();
	unbind();
	gone();

	free(chip);
	return !!failures;
}
