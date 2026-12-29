// SPDX-License-Identifier: GPL-2.0-only
/*
 * For tests/wed-vm.sh: sends the event of a PCI device that mt7915e sends when it gives
 * the WiFi chip up (mt7915_mac_chip_lost_tell()), when it is loaded. There is no PCI in
 * the emulator, so it comes from an object in a group with the name "pci". Userspace
 * sees the same ACTION, SUBSYSTEM and MT7915_CHIP.
 */
#include <linux/kobject.h>
#include <linux/module.h>
#include <linux/slab.h>
#include <linux/sysfs.h>

static char *chip = "lost";
module_param(chip, charp, 0400);
MODULE_PARM_DESC(chip, "what the event says about the chip");

static void port_release(struct kobject *kobj)
{
	kfree(kobj);
}

static const struct kobj_type port_type = {
	.release = port_release,
	.sysfs_ops = &kobj_sysfs_ops,
};
static struct kset *pci;
static struct kobject *port;

static int __init event_init(void)
{
	char text[32], *envp[] = { text, NULL };
	int ret;

	pci = kset_create_and_add("pci", NULL, kernel_kobj);
	port = kzalloc(sizeof(*port), GFP_KERNEL);
	if (!pci || !port)
		return -ENOMEM;
	port->kset = pci;
	ret = kobject_init_and_add(port, &port_type, NULL, "0001:01:00.0");
	if (ret)
		return ret;
	snprintf(text, sizeof(text), "MT7915_CHIP=%s", chip);

	return kobject_uevent_env(port, KOBJ_CHANGE, envp);
}

static void __exit event_exit(void)
{
	kobject_put(port);
	kset_unregister(pci);
}
module_init(event_init);
module_exit(event_exit);
MODULE_DESCRIPTION("the event of a lost WiFi chip, for a test in an emulator");
MODULE_LICENSE("GPL");
