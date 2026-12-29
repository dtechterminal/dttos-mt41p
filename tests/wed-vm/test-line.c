// SPDX-License-Identifier: GPL-2.0-only
/*
 * For tests/wed-vm.sh: an interrupt line as the one of a PCIe port with a dead WiFi
 * chip. The clock of QEMU's "virt" machine (PL031) pulls it and does not let go. The
 * handler is a chained one, as in pcie-mediatek.c, and has nobody to call.
 *
 * "echo <n> >/sys/module/test_line/parameters/run" pulls the line for a second:
 *   0  and nobody does anything about it
 *   1  after a plain disable_irq_nosync()
 *   2  after irq_set_status_flags(IRQ_DISABLE_UNLAZY) and disable_irq_nosync(),
 *      as airoha_wed.c does it
 *   3  the same, but after 0.2 s, from an interrupt
 */
#include <linux/delay.h>
#include <linux/hrtimer.h>
#include <linux/interrupt.h>
#include <linux/io.h>
#include <linux/irq.h>
#include <linux/irqchip/chained_irq.h>
#include <linux/irqdesc.h>
#include <linux/module.h>
#include <linux/of.h>
#include <linux/of_address.h>
#include <linux/of_irq.h>

#define RTCDR	0x00
#define RTCMR	0x04
#define RTCIMSC	0x10
#define RTCICR	0x1c

static void __iomem *rtc;
static int irq;
static unsigned long calls, calls_after;
static bool off;
static u64 end;
static struct hrtimer timer;

static void line_handler(struct irq_desc *desc)
{
	struct irq_chip *chip = irq_desc_get_chip(desc);

	chained_irq_enter(chip, desc);
	calls++;
	if (off)
		calls_after++;
	/* else the test would not end */
	if (ktime_get_ns() > end)
		writel(1, rtc + RTCICR);
	chained_irq_exit(chip, desc);
}

static void line_off(void)
{
	disable_irq_nosync(irq);
	off = true;
}

static enum hrtimer_restart line_timer(struct hrtimer *t)
{
	line_off();
	return HRTIMER_NORESTART;
}

static int line_run(const char *val, const struct kernel_param *kp)
{
	int how, ret = kstrtoint(val, 0, &how);

	if (ret || !rtc)
		return ret ? ret : -ENODEV;

	calls = calls_after = 0;
	off = false;
	if (how >= 2)
		irq_set_status_flags(irq, IRQ_DISABLE_UNLAZY);
	else
		irq_clear_status_flags(irq, IRQ_DISABLE_UNLAZY);
	if (how == 1 || how == 2)
		line_off();
	if (how == 3)
		hrtimer_start(&timer, ms_to_ktime(200), HRTIMER_MODE_REL_HARD);

	end = ktime_get_ns() + NSEC_PER_SEC;
	writel(1, rtc + RTCIMSC);
	writel(readl(rtc + RTCDR), rtc + RTCMR);
	while (ktime_get_ns() < end + 100 * NSEC_PER_MSEC)
		msleep(20);

	writel(0, rtc + RTCIMSC);
	writel(1, rtc + RTCICR);
	hrtimer_cancel(&timer);
	if (off)
		enable_irq(irq);
	return 0;
}

static int line_get(char *buf, const struct kernel_param *kp)
{
	return sprintf(buf, "%lu %lu\n", calls, calls_after);
}

static const struct kernel_param_ops line_ops = { .set = line_run, .get = line_get };
module_param_cb(run, &line_ops, NULL, 0600);
MODULE_PARM_DESC(run, "how to pull the line. Reads as the calls of the handler, and those after the line was off");

static int __init line_init(void)
{
	struct device_node *node = of_find_compatible_node(NULL, NULL, "test,line");

	if (!node)
		return -ENODEV;
	irq = irq_of_parse_and_map(node, 0);
	rtc = of_iomap(node, 0);
	of_node_put(node);
	if (!irq || !rtc)
		return -ENODEV;
	writel(0, rtc + RTCIMSC);
	writel(1, rtc + RTCICR);
	hrtimer_setup(&timer, line_timer, CLOCK_MONOTONIC, HRTIMER_MODE_REL_HARD);
	irq_set_chained_handler(irq, line_handler);
	return 0;
}
module_init(line_init);

/* no exit: it stays until the emulator ends */
MODULE_DESCRIPTION("an interrupt line that nobody serves, for a test in an emulator");
MODULE_LICENSE("GPL");
