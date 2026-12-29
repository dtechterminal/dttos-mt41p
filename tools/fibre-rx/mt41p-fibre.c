// SPDX-License-Identifier: GPL-2.0-only
/*
 * GX Group MT41P: helper for the first receive-only tests of the fibre side.
 * Loaded by hand by fibre-rx.sh, in no image, and only on this board.
 *
 * /sys/kernel/debug/mt41p-fibre/
 *   regs    the registers that say whether the laser is held off, and those the
 *           test may change, read-only. The image has no /dev/mem. None of them is
 *           the PHY's: those can hang the bus, and only its driver knows when. It
 *           shows them in /sys/kernel/debug/en7523-xpon-phy.
 *   nodes   the fibre nodes of the device tree, which are switched off there:
 *           write "optics", "phy" or "monitor" to switch them on, "off" to undo
 *
 * It writes no register. It switches nothing on unless GPIO 16 is an output
 * driven high and the pin group "pon" and the PWM leave the pin alone.
 */

#include <linux/debugfs.h>
#include <linux/io.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/of_platform.h>
#include <linux/platform_device.h>
#include <linux/seq_file.h>
#include <linux/uaccess.h>

#define TXDIS_PIN	16	/* high: laser off */
#define GPIO_DATA	0x1fbf0204
#define GPIO_OE		0x1fbf0214
#define GPIO_CTRL1	0x1fbf0220	/* 2 bits per pin, from pin 16 */
#define GPIO_PWM	0x1fbf0268	/* 1 bit per pin, from pin 16 */
#define PIN_GROUPS	0x1fa20218	/* bit 0: "pon", which holds GPIO 16 */

static const u32 regs[] = {
	GPIO_DATA, GPIO_OE, GPIO_CTRL1, GPIO_PWM,
	0x1fa20210, 0x1fa20214, PIN_GROUPS, 0x1fa20224, 0x1fa20254,
	0x1fb00070, 0x1fb00830, 0x1fb00834, 0x1fb00860, 0x1fb0092c,
};

static struct fibre_node {
	const char *step, *path;
	struct device_node *np;
	struct property *status;
	struct platform_device *pdev;
} nodes[] = {
	{ .step = "optics", .path = "/sif-clock" },
	{ .step = "optics", .path = "/i2c@1fbf8000" },
	{ .step = "phy", .path = "/pon-phy@1faf0000" },
	{ .step = "monitor", .path = "/gpon-rxmon@1fb64000" },
};

static DEFINE_MUTEX(lock);
static struct dentry *dir;

static int peek(u32 addr, u32 *val)
{
	void __iomem *p = ioremap(addr, 4);

	if (!p)
		return -ENOMEM;
	*val = readl(p);
	iounmap(p);
	return 0;
}

static int laser_held_off(void)
{
	u32 data, oe, ctrl, pwm, groups;
	int ret;

	ret = peek(GPIO_DATA, &data) ?: peek(GPIO_OE, &oe) ?: peek(GPIO_CTRL1, &ctrl) ?:
	      peek(GPIO_PWM, &pwm) ?: peek(PIN_GROUPS, &groups);
	if (ret)
		return ret;
	if ((data & BIT(TXDIS_PIN)) && (oe & BIT(TXDIS_PIN)) && (ctrl & GENMASK(1, 0)) == 1 &&
	    !(pwm & BIT(0)) && !(groups & BIT(0)))
		return 0;
	pr_err("mt41p-fibre: GPIO 16 is not held high: nothing is switched on\n");
	return -EPERM;
}

static int regs_show(struct seq_file *s, void *unused)
{
	size_t i;
	u32 val;
	int ret;

	for (i = 0; i < ARRAY_SIZE(regs); i++) {
		ret = peek(regs[i], &val);
		if (ret)
			return ret;
		seq_printf(s, "0x%08x=0x%08x\n", regs[i], val);
	}
	return 0;
}
DEFINE_SHOW_ATTRIBUTE(regs);

static void node_off(struct fibre_node *n)
{
	if (n->pdev)
		of_platform_device_destroy(&n->pdev->dev, NULL);
	n->pdev = NULL;
	if (n->status && of_add_property(n->np, n->status))
		pr_err("mt41p-fibre: %s stays without a status\n", n->path);
	n->status = NULL;
	of_node_put(n->np);
	n->np = NULL;
}

static int node_on(struct fibre_node *n)
{
	int ret;

	if (n->pdev)
		return 0;
	n->np = of_find_node_by_path(n->path);
	if (!n->np)
		return -ENODEV;
	/* a node that is on already is not ours: leave it alone */
	if (of_property_match_string(n->np, "status", "disabled")) {
		of_node_put(n->np);
		n->np = NULL;
		return -EBUSY;
	}
	n->status = of_find_property(n->np, "status", NULL);
	ret = of_remove_property(n->np, n->status);
	if (ret) {
		n->status = NULL;
		node_off(n);
		return ret;
	}
	n->pdev = of_platform_device_create(n->np, NULL, NULL);
	if (!n->pdev) {
		node_off(n);
		return -ENODEV;
	}
	return 0;
}

static void all_off(void)
{
	int i;

	for (i = ARRAY_SIZE(nodes) - 1; i >= 0; i--)
		if (nodes[i].np)
			node_off(&nodes[i]);
}

static int nodes_show(struct seq_file *s, void *unused)
{
	size_t i;

	mutex_lock(&lock);
	for (i = 0; i < ARRAY_SIZE(nodes); i++)
		seq_printf(s, "%s %s %s\n", nodes[i].step, nodes[i].path, nodes[i].pdev ? "on" : "off");
	mutex_unlock(&lock);
	return 0;
}

static int nodes_open(struct inode *inode, struct file *file)
{
	return single_open(file, nodes_show, NULL);
}

static ssize_t nodes_write(struct file *file, const char __user *ubuf, size_t count, loff_t *pos)
{
	bool known = false;
	char buf[16];
	ssize_t len;
	size_t i;
	int ret;

	len = simple_write_to_buffer(buf, sizeof(buf) - 1, pos, ubuf, count);
	if (len < 0 || (size_t)len != count)
		return -EINVAL;
	buf[len] = 0;

	mutex_lock(&lock);
	if (sysfs_streq(buf, "off")) {
		all_off();
		mutex_unlock(&lock);
		return count;
	}
	ret = laser_held_off();
	for (i = 0; !ret && i < ARRAY_SIZE(nodes); i++) {
		if (!sysfs_streq(buf, nodes[i].step))
			continue;
		known = true;
		ret = node_on(&nodes[i]);
	}
	mutex_unlock(&lock);
	return ret ?: known ? count : -EINVAL;
}

static const struct file_operations nodes_fops = {
	.owner = THIS_MODULE,
	.open = nodes_open,
	.read = seq_read,
	.write = nodes_write,
	.llseek = seq_lseek,
	.release = single_release,
};

static int __init mt41p_fibre_init(void)
{
	if (!of_machine_is_compatible("gxgroup,mt41p"))
		return -ENODEV;
	dir = debugfs_create_dir("mt41p-fibre", NULL);
	debugfs_create_file("regs", 0400, dir, NULL, &regs_fops);
	debugfs_create_file("nodes", 0600, dir, NULL, &nodes_fops);
	return 0;
}

static void __exit mt41p_fibre_exit(void)
{
	debugfs_remove_recursive(dir);
	mutex_lock(&lock);
	all_off();
	mutex_unlock(&lock);
}

module_init(mt41p_fibre_init);
module_exit(mt41p_fibre_exit);

MODULE_DESCRIPTION("GX Group MT41P fibre test helper, receive-only");
MODULE_LICENSE("GPL");
