/* SPDX-License-Identifier: GPL-2.0-only */
/* As much of the kernel as airoha_wed.c needs, made up. Three reports of an error
 * (assert) are part of the test: a lock taken twice, RCU used without the lock, an
 * interrupt switched on that is on.
 */
#pragma once
#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <assert.h>
typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;
typedef u16 __le16;
typedef u32 __le32;
typedef u32 dma_addr_t;
typedef u64 phys_addr_t;
#define __iomem
#define __rcu
#define __releases(x)
#define __packed __attribute__((packed))
#define __aligned(x) __attribute__((aligned(x)))
#define BIT(n) (1u << (n))
#define GENMASK(h, l) ((u32)(((1ull << ((h) - (l) + 1)) - 1) << (l)))
#define __bf(m) __builtin_ctz(m)
#define FIELD_PREP(m, v) (((u32)(v) << __bf(m)) & (m))
#define FIELD_GET(m, v) (((v) & (m)) >> __bf(m))
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define PAGE_SIZE 4096u
#define GFP_KERNEL 0
#define likely(x) (x)
#define unlikely(x) (x)
#define for_each_set_bit(i, p, n)     \
	for ((i) = 0; (i) < (n); (i)++) \
		if (*(p) >> (i) & 1)
#define cpu_to_le32(x) (x)
#define READ_ONCE(x) (x)
#define WRITE_ONCE(x, v) ((x) = (v))
#define WARN_ON(x)                               \
	({                                       \
		bool __c = !!(x);                \
		if (__c)                         \
			printf("WARN %s\n", #x); \
		__c;                             \
	})
#define WARN_ON_ONCE WARN_ON
#define ENOTSUPP 524
#define THIS_MODULE 0
struct module;
extern int mod_refs;
#define try_module_get(m) (mod_refs++, true)
#define module_put(m) (mod_refs--)
#define MODULE_AUTHOR(x)
#define MODULE_DESCRIPTION(x)
#define MODULE_LICENSE(x)
#define MODULE_PARM_DESC(n, x)
#define module_param_named(n, v, t, m)              \
	_Static_assert((m) == 0444, "only to read"); \
	static bool *const param_##n = &(v)
struct mutex {
	int l;
};
#define DEFINE_MUTEX(n) struct mutex n
#define mutex_lock(m) (assert(!(m)->l), (m)->l = 1)
#define mutex_unlock(m) (assert((m)->l), (m)->l = 0)
#define lockdep_is_held(m) ((m)->l)
extern int rcu_held;
#define rcu_read_lock() (rcu_held++)
#define rcu_read_unlock() (rcu_held--)
#define rcu_read_lock_held() rcu_held
#define RCU_LOCKDEP_WARN(c, m) assert(!(c))
#define rcu_dereference(p) (p)
#define rcu_dereference_protected(p, c) \
	({                              \
		assert(c);              \
		p;                      \
	})
#define rcu_assign_pointer(p, v) ((p) = (v))
#define RCU_INIT_POINTER(p, v) ((p) = (v))
#define synchronize_rcu() \
	do {              \
	} while (0)
struct device_node {
	u32 reg;
};
struct device {
	const char *name;
	struct device *parent;
	struct device_node *of_node;
	void *drv;
};
#define dev_of_node(d) ((d)->of_node)
extern bool verbose;
extern int said; /* how often there was something wrong */
extern char kernel_log[16384];
extern size_t kernel_log_len;
#define __printk(f, ...)                                                       \
	(kernel_log_len += snprintf(kernel_log + kernel_log_len,               \
				    sizeof(kernel_log) - kernel_log_len, f,    \
				    ##__VA_ARGS__),                            \
	 kernel_log_len = kernel_log_len < sizeof(kernel_log) - 1 ?            \
				  kernel_log_len :                             \
				  sizeof(kernel_log) - 1)
#define dev_err(d, f, ...)                     \
	(said++, __printk("err " f, ##__VA_ARGS__), \
	 verbose ? printf("err %s: " f, (d)->name, ##__VA_ARGS__) : 0)
#define dev_info(d, f, ...)              \
	(__printk(f, ##__VA_ARGS__), \
	 verbose ? printf("    %s: " f, (d)->name, ##__VA_ARGS__) : 0)
#define dev_warn dev_err
#define dev_warn_ratelimited dev_err
#define dev_err_probe(d, e, f, ...) (dev_err(d, f, ##__VA_ARGS__), (int)(e))
#define IS_ERR(p) ((unsigned long)(p) >= (unsigned long)-4095)
#define PTR_ERR(p) ((long)(p))
struct resource {
	u64 start, end;
};
#define resource_size(r) ((r)->end - (r)->start + 1)
struct platform_device {
	struct device dev;
	struct resource res[2];
	void *map[2];
	int irq;
};
#define platform_set_drvdata(p, d) ((p)->dev.drv = (d))
#define platform_get_drvdata(p) ((p)->dev.drv)
#define platform_get_irq(p, i) ((p)->irq)
/* the device tree has this name for the line of a PCIe port */
#define platform_get_irq_byname_optional(p, n) (assert(!strcmp(n, "pcie_irq")), (p)->irq)
#define to_platform_device(d) ((struct platform_device *)(d))
#define dev_is_platform(d) ((d) != NULL)
static inline void *
devm_platform_get_and_ioremap_resource(struct platform_device *p, int i,
				       struct resource **r)
{
	*r = &p->res[i];
	return p->map[i];
}
#define devm_kzalloc(d, s, g) calloc(1, s)
extern int irq_off[256];
#define disable_irq(i) (irq_off[i]++)
/* As the GICv3 of the kernel does it: "disabled" is only a mark that the handler of a
 * normal interrupt looks at. The handler of a PCIe port never does (a chained one). The
 * line itself goes off only with IRQ_DISABLE_UNLAZY.
 */
extern bool irq_unlazy[256], irq_masked[256];
#define IRQ_DISABLE_UNLAZY 1
#define irq_set_status_flags(i, f) ((f) == IRQ_DISABLE_UNLAZY ? irq_unlazy[i] = true : (abort(), 0))
#define disable_irq_nosync(i) (irq_off[i]++, irq_masked[i] |= irq_unlazy[i])
#define enable_irq(i) \
	(assert(irq_off[i] > 0), --irq_off[i] ? 0 : (irq_masked[i] = false))
typedef int spinlock_t;
#define spin_lock_init(l) (*(l) = 0)
#define spin_lock_irqsave(l, f) (assert(!*(l)), (f) = *(l) = 1)
#define spin_unlock_irqrestore(l, f) (assert(*(l) == (f)), *(l) = 0)
#define DMA_BIT_MASK(n) (n)
#define dma_set_mask_and_coherent(d, m) 0
struct pci_bus;
struct pci_host_bridge {
	struct device dev;
};
struct pci_bus {
	struct pci_host_bridge *b;
};
struct pci_dev {
	struct device dev;
	struct pci_bus *bus;
	int error_state;
	u16 command;
	int irq;
};
#define pci_find_host_bridge(b_) ((b_)->b)
#define pci_name(p) ((p)->dev.name)
static inline int of_address_to_resource(struct device_node *n, int i,
					 struct resource *r)
{
	if (!n)
		return -EINVAL;
	r->start = n->reg;
	return 0;
}
/* memory */
struct page {
	void *v;
};
extern long mem;
extern int fail_after;
static inline bool __fail(void)
{
	return fail_after >= 0 && fail_after-- == 0;
}
#define kcalloc(n, s, g) (__fail() ? NULL : (mem++, calloc(n, s)))
#define kfree(p) (mem--, free(p))
extern u32 next_phys;
/* tells the test where the memory of a ring is */
void coherent(u32 phys, void *v, size_t s);
static inline void *dma_alloc_coherent(struct device *d, size_t s,
				       dma_addr_t *p, int g)
{
	void *v;

	if (__fail())
		return NULL;
	mem++;
	*p = next_phys;
	next_phys += (s + 0xfff) & ~0xfff;
	v = calloc(1, s);
	coherent(*p, v, s);
	return v;
}
#define dma_free_coherent(d, s, v, p) (mem--, free(v))
static inline struct page *__dev_alloc_page(int g)
{
	struct page *p;
	if (__fail())
		return NULL;
	mem++;
	p = malloc(sizeof(*p));
	p->v = calloc(1, PAGE_SIZE);
	return p;
}
#define __free_page(p_)                  \
	({                               \
		struct page *__p = (p_); \
		mem--;                   \
		free(__p->v);            \
		free(__p);               \
	})
#define page_to_virt(p) ((p)->v)
static inline dma_addr_t dma_map_page(struct device *d, struct page *p, int o,
				      int s, int dir)
{
	dma_addr_t a = next_phys;
	next_phys += PAGE_SIZE;
	return a;
}
#define dma_mapping_error(d, a) 0
#define dma_unmap_page(d, a, s, r) \
	do {                       \
	} while (0)
#define dma_sync_single_for_cpu(...) \
	do {                         \
	} while (0)
#define dma_sync_single_for_device(...) \
	do {                            \
	} while (0)
#define DMA_BIDIRECTIONAL 0
/* registers */
u32 readl(void *a);
void writel(u32 v, void *a);
void *ioremap(u64 phys, size_t len);
extern int mapped;
#define iounmap(p) (mapped--)
#define readl_poll_timeout(a, v, c, s, t)       \
	({                                      \
		int __i;                        \
		for (__i = 0; __i < 5; __i++) { \
			(v) = readl(a);         \
			if (c)                  \
				break;          \
		}                               \
		(c) ? 0 : -ETIMEDOUT;           \
	})
/* flows */
struct airoha_ppe_dev {
	int x;
};
#define AIROHA_PPE_WCID_ALL 0xffff
int airoha_ppe_wdma_flush(u8 i, u16 w);
struct airoha_ppe_dev *airoha_ppe_get_dev(struct device *d);
void airoha_ppe_put_dev(struct airoha_ppe_dev *p);
int airoha_ppe_dev_setup_tc_block_cb(struct airoha_ppe_dev *p, void *t);
#ifdef FLOW_UNBIND /* patch 0026 */
#define airoha_ppe_dev_flow_unbind airoha_ppe_dev_flow_unbind
void airoha_ppe_dev_flow_unbind(struct airoha_ppe_dev *p);
#endif
struct list_head {
	struct list_head *n, *p;
};
#define LIST_HEAD(n_) struct list_head n_ = { &n_, &n_ }
#define list_add_tail(a, b) \
	do {                \
	} while (0)
#define list_del(a) \
	do {        \
	} while (0)
enum tc_setup_type { TC_SETUP_BLOCK, TC_SETUP_FT, TC_SETUP_CLSFLOWER };
enum {
	FLOW_BLOCK_BIND,
	FLOW_BLOCK_UNBIND,
	FLOW_BLOCK_BINDER_TYPE_CLSACT_INGRESS
};
struct flow_block;
struct flow_block_cb {
	struct list_head driver_list;
	int ref;
};
struct flow_block_offload {
	int command, binder_type;
	struct list_head *driver_block_list;
	struct flow_block *block;
};
struct net_device {
	int x;
};
struct sk_buff;
#define tc_can_offload(d) true
extern struct flow_block_cb *the_cb;
#define flow_block_cb_lookup(b, c, i) the_cb
#define flow_block_cb_alloc(c, i, p, r) (the_cb = calloc(1, sizeof(*the_cb)))
#define flow_block_cb_incref(c) ((c)->ref++)
#define flow_block_cb_decref(c) (--(c)->ref)
#define flow_block_cb_add(c, f) \
	do {                    \
	} while (0)
#define flow_block_cb_remove(c, f) (free(c), the_cb = NULL)
struct seq_file {
	void *private;
};
extern char seq_text[65536];
extern int seq_len;
#define seq_printf(s, ...)                                              \
	(seq_len += snprintf(seq_text + seq_len, sizeof(seq_text) - seq_len, \
			     __VA_ARGS__))
#define seq_puts(s, t) seq_printf(s, "%s", t)
#define seq_putc(s, c) seq_printf(s, "%c", c)
#define DEFINE_SHOW_ATTRIBUTE(n) static const int n##_fops
#define debugfs_create_dir(n, p) NULL
#define debugfs_create_file(n, m, d, p, f) ((void)(f))
#define debugfs_remove(d) \
	do {              \
	} while (0)
struct dentry;
struct of_device_id {
	const char *compatible;
};
struct platform_driver {
	int (*probe)(struct platform_device *);
	void (*remove)(struct platform_device *);
	struct {
		const char *name;
		const struct of_device_id *of_match_table;
		bool suppress_bind_attrs;
	} driver;
};
#define module_platform_driver(d) struct platform_driver *the_driver = &d
#define container_of(p, t, m) ((t *)((char *)(p) - offsetof(t, m)))
