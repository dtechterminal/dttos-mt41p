// SPDX-License-Identifier: GPL-2.0-only
/* For tests/fibre-vm.sh: stands for the "art" volume. The calibration is made up. */
#include <linux/module.h>
#include <linux/nvmem-provider.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/unaligned.h>

#define CAL	0x60000

/* offset and value, the rest is not set */
static const u32 cal[][2] = {
	{ 0x00, 0x04500580 }, { 0x04, 0x02340123 }, { 0x0c, 0x22330000 }, { 0x20, 0x00280018 },
	{ 0x40, 180U << 16 | 20000 }, { 0x50, 40000U << 16 | 20000 }, { 0x54, 10000U << 16 | 5000 },
	{ 0x58, 1000U << 16 | 600 }, { 0x94, 0xa7050701 },
};

static int art_read(void *priv, unsigned int off, void *val, size_t n)
{
	u8 word[4], *out = val;
	size_t i, k;

	for (i = 0; i < n; i++, off++) {
		out[i] = 0xff;
		for (k = 0; k < ARRAY_SIZE(cal); k++) {
			if (off < CAL + cal[k][0] || off >= CAL + cal[k][0] + 4)
				continue;
			put_unaligned_le32(cal[k][1], word);
			out[i] = word[off & 3];
		}
	}
	return 0;
}

static int art_probe(struct platform_device *pdev)
{
	struct nvmem_config config = {
		.dev = &pdev->dev,
		.name = "art",
		.size = 0x80000,
		.word_size = 1,
		.stride = 1,
		.read_only = true,
		.reg_read = art_read,
	};

	return PTR_ERR_OR_ZERO(devm_nvmem_register(&pdev->dev, &config));
}

static const struct of_device_id art_ids[] = { { .compatible = "test,art" }, {} };

static struct platform_driver art_driver = {
	.probe = art_probe,
	.driver = { .name = "test-art", .of_match_table = art_ids },
};
module_platform_driver(art_driver);

MODULE_DESCRIPTION("made-up calibration for a test");
MODULE_LICENSE("GPL");
