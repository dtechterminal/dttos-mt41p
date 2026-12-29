// SPDX-License-Identifier: GPL-2.0-only
/*
 * For tests/fibre-vm.sh: does anybody get at the PHY while its receiver is in reset?
 * The registers are memory there and never hang. So this looks at the reset bits
 * through a mapping of its own, on every core, and as soon as they are on it reads
 * through the driver. The driver has to make it wait until they are off.
 *
 * /sys/module/test_pulse/parameters/
 *   pulses  resets seen while the PHY was running (not those of its set-up)
 *   met     reads that came back in the middle of one
 */
#include <linux/delay.h>
#include <linux/device.h>
#include <linux/io.h>
#include <linux/kthread.h>
#include <linux/module.h>
#include <linux/platform_device.h>

#define PHY	0x1faf0000
#define READY	0x104		/* bit 0: the set-up is done */
#define SET3	0x108
#define PULSE	(BIT(31) | BIT(27))

static unsigned int pulses, met;
module_param(pulses, uint, 0444);
module_param(met, uint, 0444);

static struct task_struct *task[NR_CPUS];
static void __iomem *regs;

static bool pulse_on(void)
{
	return (readl(regs + SET3) & PULSE) == PULSE;
}

static int watch(void *unused)
{
	u32 (*read)(void *priv, u32 reg);
	struct device *dev;

	while (!kthread_should_stop()) {
		usleep_range(200, 300);
		if (!pulse_on() || !(readl(regs + READY) & 1))
			continue;
		dev = bus_find_device_by_name(&platform_bus_type, NULL, "1faf0000.pon-phy");
		read = __symbol_get("airoha_xpon_phy_read");
		if (dev && read) {
			pulses++;
			read(dev_get_drvdata(dev), READY);
			met += pulse_on();
		}
		if (read)
			__symbol_put("airoha_xpon_phy_read");
		put_device(dev);
		while (pulse_on())
			usleep_range(200, 300);
	}
	return 0;
}

static void pulse_exit(void)
{
	int cpu;

	for_each_possible_cpu(cpu)
		if (!IS_ERR_OR_NULL(task[cpu]))
			kthread_stop(task[cpu]);
	iounmap(regs);
}

static int __init pulse_init(void)
{
	int cpu;

	regs = ioremap(PHY, 0x200);
	if (!regs)
		return -ENOMEM;
	for_each_online_cpu(cpu) {
		task[cpu] = kthread_run_on_cpu(watch, NULL, cpu, "test-pulse/%u");
		if (IS_ERR(task[cpu])) {
			pulse_exit();
			return -ENOMEM;
		}
	}
	return 0;
}

module_init(pulse_init);
module_exit(pulse_exit);

MODULE_DESCRIPTION("looks for reads during a reset of the PHY, for a test");
MODULE_LICENSE("GPL");
