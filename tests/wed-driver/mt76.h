/* SPDX-License-Identifier: GPL-2.0-only */
/* What the functions of mt76 in real.c need, for reset.c. types.h and real.c are
 * taken from the sources by extract.py, dma.h and regs.h are the ones of mt76.
 */
#pragma once
#define __ARG_PLACEHOLDER_1 0,
#define __take_second(a, b, ...) b
#define ___is_enabled(x) __take_second(x 1, 0)
#define __is_enabled(x) ___is_enabled(__ARG_PLACEHOLDER_##x)
#define IS_ENABLED(x) __is_enabled(x)

#define ERR_PTR(e) ((void *)(long)(e))
#define cpu_to_le16(x) (x)
#define nothing(...) do {} while (0)
#define wmb nothing
#define spin_lock_bh nothing
#define spin_unlock_bh nothing
#define atomic_set(a, v) (*(a) = (v))
#define trace_reg_rr nothing
#define trace_reg_wr nothing
#define trace_dev_irq nothing
#define get_unaligned_le32(p) ({ u32 v_; memcpy(&v_, p, 4); v_; })
#define put_unaligned_le32(v, p) ({ u32 v_ = (v); memcpy(p, &v_, 4); })
#define local_bh_disable nothing
#define local_bh_enable nothing
#define lockdep_assert_held nothing
#define wake_up nothing
#define wiphy_lock nothing
#define wiphy_unlock nothing
#define list_empty(l) true
#define list_del_init nothing
#define list_for_each_entry_safe(p, n, l, m) for (n = p = NULL; n; )
#define netdev_priv(d) ((void *)(d))
#define wiphy_name(w) "phy0"
#define U16_MAX 0xffff
#define __user

struct napi_struct { bool on; };
struct work_struct { bool queued; };
struct tasklet_struct { bool pending; };
struct mt76_connac_reg_map { u32 phys, maps, size; };
enum { FW_STATE_FW_DOWNLOAD = 1, FW_STATE_RDY = 7 };
typedef int irqreturn_t;
enum { IRQ_NONE, IRQ_HANDLED };
#define from_tasklet(d, t, m) container_of(t, typeof(*(d)), m)
#define kmalloc(s, g) (mem++, malloc(s))
#define scnprintf snprintf
#define simple_read_from_buffer(to, count, pos, from, len) (memcpy(to, from, len), len)
#define copy_from_user(to, from, n) (memcpy(to, from, n), 0)
extern unsigned long jiffies;
#define HZ 100
#define time_after(a, b) ((long)((b) - (a)) < 0)

/* PCI: only what the driver does to the command register and the state. Bit 10 is
 * "no INTx". It goes away in pci_enable_device(), and an MSI sets it.
 */
struct pci_device_id { u32 device; };
extern bool has_msi;
#define pcim_enable_device(p) ((p)->command = ((p)->command | 2) & ~0x400, 0)
#define pcim_iomap_regions(p, b, n) 0
extern void *window_of_chip;
#define pcim_iomap_table(p) (&window_of_chip)
#define pci_set_master(p) ((p)->command |= 4)
#define pci_alloc_irq_vectors(p, a, b, f) ((p)->command |= 0x400, has_msi = true, 1)
#define pci_free_irq_vectors(p) \
	(has_msi ? (p)->command &= ~0x400 : 0, has_msi = false)
#define dma_set_mask(d, m) 0
#define devm_request_irq(...) 0
#define devm_free_irq nothing
#define KBUILD_MODNAME "mt7915e"
#define IRQF_SHARED 0
#define PCI_IRQ_ALL_TYPES 0
enum { pci_channel_io_normal, pci_channel_io_perm_failure };
#define PCI_COMMAND 4
#define to_pci_dev(d) container_of(d, struct pci_dev, dev)
#define pci_channel_offline(p) ((p)->error_state != pci_channel_io_normal)
#define pci_clear_master(p) ((p)->command &= ~4)
#define pci_intx(p, on) ((p)->command = ((p)->command & ~0x400) | ((on) ? 0 : 0x400))
#define pci_read_config_word(p, r, v) (*(v) = (p)->command)
extern int devices_held;
#define get_device(d) (devices_held++, (d))
#define put_device(d) ((d) ? devices_held-- : 0)
#define devres_open_group(d, i, g) ((void *)1)
#define devres_remove_group nothing
#define devres_release_group nothing
struct ieee80211_hw { void *wiphy, *priv; };
struct file { void *private_data; };
struct sk_buff { u8 *data; u32 len; };
#define skb_pull(s, n) ((s)->data += (n), (s)->len -= (n))
#define kstrtou16_from_user(from, count, base, to) (*(to) = atoi(from), 0)
enum ieee80211_reconfig_type { IEEE80211_RECONFIG_TYPE_RESTART };
struct ieee80211_sta;
struct mt76_dev;
struct mt76_phy;
struct mt76_wcid;
struct mt76_reg_pair;
struct mt76_txwi_cache;
struct page_pool;
struct airoha_npu_tx_dma_desc { int unused; };
struct airoha_npu_rx_dma_desc { int unused; };
enum mt76_bus_type { MT76_BUS_MMIO };
enum { WFDMA0, WFDMA1, WFDMA_EXT };
enum { IEEE80211_AC_VO, IEEE80211_AC_VI, IEEE80211_AC_BE, IEEE80211_AC_BK };

#include "types.h"
bool ____mt76_poll_msec(struct mt76_dev *dev, u32 offset, u32 mask, u32 val,
			int timeout, int tick);
#define __mt76_poll(d, o, m, v, t) ____mt76_poll_msec(d, o, m, v, t, 1)

struct mt76_queue_entry { struct mt76_txwi_cache *txwi; };
struct mt76_driver_ops { u32 drv_flags; };
#define MT_DRV_TXWI_NO_FREE 0
struct mt76_phy {
	struct mt76_dev *dev;
	struct ieee80211_hw *hw;
	void *priv;
	unsigned long state;
	u8 band_idx;
	int mac_work;
	struct mt76_queue *q_tx[__MT_TXQ_MAX];
};
struct mt76_connac2_mcu_txd { int unused; };
struct mt76_connac2_mcu_rxd { u8 seq; };
struct mt76_mcu_ops {
	unsigned int max_retry;
	u32 headroom;
	int (*mcu_skb_prepare_msg)(struct mt76_dev *dev, struct sk_buff *skb, int cmd,
				   int *seq);
	int (*mcu_skb_send_msg)(struct mt76_dev *dev, struct sk_buff *skb, int cmd,
				int *seq);
	int (*mcu_parse_response)(struct mt76_dev *dev, int cmd, struct sk_buff *skb,
				  int seq);
	void (*mcu_cmd_lost)(struct mt76_dev *dev, int cmd);
};
struct mt76_dev {
	struct mt76_phy phy, *phys[__MT_MAX_BAND];
	struct device *dev, *dma_dev;
	const struct mt76_bus_ops *bus;
	const struct mt76_queue_ops *queue_ops;
	const struct mt76_driver_ops *drv;
	const struct mt76_mcu_ops *mcu_ops;
	struct {
		void *regs;
		u32 irqmask;
		int irq_lock;
		bool lost;
		struct mtk_wed_device wed;
	} mmio;
	int bus_hung;
	struct mt76_queue q_rx[__MT_RXQ_MAX], *q_mcu[__MT_MCUQ_MAX];
	struct napi_struct napi[__MT_RXQ_MAX], tx_napi;
	struct tasklet_struct irq_tasklet;
	int tx_worker, tx_wait, token, lock, sta_poll_lock, wq;
	struct mutex mutex;
	struct { int wait, res_q; } mcu;
	bool worker_on;
	void *tx_napi_dev;
	u32 rx_token_size;
	u32 wcid_mask[8];
};
int mt76_wed_dma_setup(struct mt76_dev *dev, struct mt76_queue *q, bool reset);

#include "dma.h"
#include "regs.h"

struct mt7915_dev;
struct mt7915_phy {
	struct mt76_phy *mt76;
	struct mt7915_dev *dev;
	u64 omac_mask;
	bool wed_hold, counter_reset;
};
struct mt7915_hif { struct device *dev; int index, irq; bool used, intx_off; };
/* the second function of each chip in the PC, as mt7915_pci_hif2_probe() lists them */
extern struct mt7915_hif hifs[2];
#define list_for_each_entry(p, list, member) for (p = hifs; p < hifs + 2; p++)
struct mt7915_twt_flow { int list, id; };
struct mt7915_sta { struct { int flowid_mask; struct mt7915_twt_flow flow[8]; } twt; };
struct mt7915_dev {
	union { struct mt76_dev mt76; struct mt76_phy mphy; };
	struct mt7915_hif *hif2;
	struct mt7915_reg_desc reg;
	u8 q_id[MT7915_MAX_QUEUE];
	u32 q_int_mask[MT7915_MAX_QUEUE], wfdma_mask;
	struct mt7915_phy phy, *rdd2_phy;
	struct work_struct reset_work, dump_work;
	struct {
		u32 state, wa_reset_count, wm_reset_count;
		bool hw_full_reset, hw_init_done, restart;
		const char *lost;
		bool lost_done, lost_told, wed_trial;
		unsigned long wed_trial_until;
	} recovery;
	int reset_wait, sta_rc_list, twt_list;
	struct { int table_mask, n_agrt; } twt;
	bool dbdc_support;
	struct { bool saved; u32 ext1, ctxd, ctxd_unknown; } wed_dma;
};
#define mt76_hw(d) ((d)->mphy.hw)
#define is_mt7915(d) false
#define is_mt7916(d) true
#define is_mt798x(d) false
#define is_mt7992(d) false
#define dev_is_pci(d) true
#define MT7915_WED_V1_WCID_NUM 256
#define MT7915_WATCHDOG_TIME 0
#define IEEE80211_IFACE_SKIP_SDATA_NOT_IN_DRIVER 0
#define mt7915_ext_phy(d) \
	((d)->mt76.phys[MT_BAND1] ? (struct mt7915_phy *)(d)->mt76.phys[MT_BAND1]->priv : NULL)
enum { MT76_STATE_INITIALIZED, MT76_STATE_RUNNING, MT76_STATE_MCU_RUNNING, MT76_RESET,
       MT76_MCU_RESET };

static bool test_bit(int i, unsigned long *m) { return *m >> i & 1; }
static void set_bit(int i, unsigned long *m) { *m |= 1ul << i; }
static void clear_bit(int i, unsigned long *m) { *m &= ~(1ul << i); }
static bool test_and_clear_bit(int i, unsigned long *m)
{
	bool was = test_bit(i, m);

	clear_bit(i, m);
	return was;
}
static bool test_and_set_bit(int i, unsigned long *m)
{
	bool was = test_bit(i, m);

	set_bit(i, m);
	return was;
}

static struct mt7915_phy *mt7915_hw_phy(struct ieee80211_hw *hw)
{
	return ((struct mt76_phy *)hw->priv)->priv;
}
#define mt7915_hw_dev(hw) (mt7915_hw_phy(hw)->dev)

static bool mt7915_wed_is_v1(struct mt7915_dev *dev)
{
	return mtk_wed_device_active(&dev->mt76.mmio.wed);
}

static u32 __mt7915_reg_remap_addr(struct mt7915_dev *dev, u32 addr)
{
	return 0;
}

/* reset.c has these */
static void memcpy_fromio(void *to, void *from, size_t len);
static void rtnl_lock(void);
static void rtnl_unlock(void);
static void cfg80211_shutdown_all_interfaces(void *wiphy);
#define KOBJ_CHANGE "change"
static void tell_userspace(const char *action, char **env);
#define kobject_uevent_env(k, action, env) tell_userspace(action, env)
static void freeing(const char *what);
static int frames_freed;
#define mt76_connac2_tx_token_put(d) \
	(frames_freed++, freeing("the frames that were sent"))
static void woken(void);
#define ieee80211_wake_queues(hw) woken()
static void mt76_connac_mcu_restart(struct mt76_dev *dev);
static void mt76_connac_mcu_set_pm(struct mt76_dev *dev, int band, int on);
static void worker(struct mt76_dev *dev, bool on);
#define mt76_worker_disable(w) worker(&dev->mt76, false)
#define mt76_worker_enable(w) worker(&dev->mt76, true)
static struct mt7915_dev *mt7915_mmio_probe(struct device *pdev, void *base, u32 id);
static int mt7915_mmio_wed_init(struct mt7915_dev *dev, void *pdev, bool pci, int *irq);
static struct mt7915_hif *mt7915_pci_init_hif2(struct pci_dev *pdev);
static int mt7915_register_device(struct mt7915_dev *dev);
static void napi_enable(struct napi_struct *n);
static void napi_disable(struct napi_struct *n);
static void tasklet_kill(struct tasklet_struct *t);
static void queue_work(int wq, struct work_struct *w);
static void msleep(int ms);
static bool mt7915_wait_reset_state(struct mt7915_dev *dev, u32 state);
static int mt7915_load_firmware(struct mt7915_dev *dev);
static int mt7915_run(struct ieee80211_hw *hw);
int mt76_mcu_send_msg(struct mt76_dev *dev, int cmd, const void *data, int len, bool wait);
/* real.c has these further down */
bool mt7915_mac_chip_lost(struct mt7915_dev *dev, const char *why);
void mt7915_mac_chip_off(struct mt7915_dev *dev);
void mt7915_reset(struct mt7915_dev *dev);
int mt7915_mcu_init_firmware(struct mt7915_dev *dev);
void mt7915_mcu_restore_red(struct mt7915_dev *dev);
static struct mt76_queue *mt76_init_queue(struct mt76_dev *dev, int qid, int idx, int n,
					  int ring_base, void *wed, u32 flags);
static void ieee80211_restart_hw(struct ieee80211_hw *hw);
#define tasklet_schedule(t) ((t)->pending = true)
#define napi_schedule nothing
#define dmam_alloc_coherent dma_alloc_coherent

/* only that they are called, or not even that */
#define idr_init nothing
#define cancel_delayed_work_sync nothing
#define cfg80211_background_cac_abort nothing
#define ieee80211_stop_queues nothing
#define ieee80211_queue_delayed_work nothing
#define ieee80211_iterate_active_interfaces_atomic nothing
#define netif_napi_add_tx nothing
#define mt7915_global_wcid_init nothing
#define mt7915_init_led_mux nothing
#define mt7915_init_txpower nothing
#define mt7915_mac_init nothing
#define mt7915_mac_reset_key_pn nothing
#define mt7915_mac_reset_sta_ps nothing
#define mt7915_update_beacons nothing
#define mt7915_wcid_hold nothing
#define mt7986_wmac_disable nothing
#define mt7986_wmac_enable nothing
#define mt76_abort_scan nothing
#define mt76_connac2_mcu_fill_message NULL
#define mt76_pci_disable_aspm nothing
#define mt76_free_device nothing
#define mt7915_pci_hif2_probe(p) (-ENODEV)
#define mt76_connac_mcu_del_wtbl_all nothing
#define mt76_dma_attach nothing
#define mt76_dma_queue_magic_cnt_init nothing
#define mt76_dma_rx_cleanup nothing
#define mt76_dma_tx_cleanup_idx nothing
#define mt76_testmode_reset nothing
#define mt7915_mcu_set_mac nothing
#define skb_queue_purge nothing
#define tasklet_disable nothing
#define mt76_npu_fill_rx_queue nothing
#define mt76_npu_queue_setup nothing
#define mt76_npu_txdesc_cleanup nothing
#define mt76_put_txwi nothing
#define mt76_queue_tx_complete nothing
#define mt76_reset_device nothing
#define mt76_tx_status_check nothing
#define mt76_txq_schedule_all nothing
#define mt76_wed_dma_reset nothing
#define mt76_create_page_pool(d, q) 0
#define mt76_npu_device_active(d) false
#define mt76_dma_rx_poll NULL
#define mt7915_poll_tx NULL
#define mt7915_mcu_fw_debug_set(d, t, l) 0
#define mt7915_mcu_get_chan_mib_info(p, r) 0
#define mt7915_mcu_init_rx_airtime(d) 0
#define mt7915_mcu_send_message NULL
#define mt7915_mcu_set_eeprom(d) 0
#define mt7915_mcu_set_muru_ctrl(d, c, v) 0
#define mt7915_mcu_set_mwds(d, on) 0
#define mt7915_mcu_set_wed_version(d) 0
#define mt7915_mcu_wed_enable_rx_stats(d) 0
#define mt7915_txbf_init(d) 0
