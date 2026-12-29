// SPDX-License-Identifier: GPL-2.0-only
/*
 * Prints three registers of the packet buffer (PSE) of the GX Group MT41P to the
 * kernel log when it is loaded. It only reads, and only these: the driver for the
 * Ethernet reads all three as well. There is no parameter on purpose.
 *
 * Not in the image. What it read is in notes/board-facts.md, "Hardware NAT".
 */

#define pr_fmt(fmt) KBUILD_MODNAME ": " fmt

#include <linux/io.h>
#include <linux/module.h>
#include <linux/of.h>

static const struct {
	phys_addr_t addr;
	const char *name;
} regs[] = {
	{ 0x1fb5008c, "size of the buffer in pages" },
	{ 0x1fb50090, "low limit << 16 | all reservations" },
	{ 0x1fb50094, "middle limit << 16 | high limit" },
};

static int __init mt41p_pse_init(void)
{
	int i;

	if (!of_machine_is_compatible("gxgroup,mt41p"))
		return -ENODEV;

	for (i = 0; i < ARRAY_SIZE(regs); i++) {
		const void __iomem *reg = ioremap(regs[i].addr, 4);

		if (!reg)
			return -ENOMEM;

		pr_info("%pa = 0x%08x  %s\n", &regs[i].addr, readl(reg),
			regs[i].name);
		iounmap((void __iomem *)reg);
	}

	return 0;
}
module_init(mt41p_pse_init);

/* only so that it can be unloaded, and loaded again for new values */
static void __exit mt41p_pse_exit(void)
{
}
module_exit(mt41p_pse_exit);

MODULE_DESCRIPTION("Prints the packet buffer registers of the GX Group MT41P");
MODULE_LICENSE("GPL");
