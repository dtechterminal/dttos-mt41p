/* SPDX-License-Identifier: GPL-2.0-only */
/* What the functions in real.c need of the kernel, of mac80211 and of mt76, on
 * the PC. Structures have only the fields that are used. What says "for the test"
 * is not in the sources.
 */
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;
typedef int16_t s16;
typedef int64_t time64_t;

/* ---- the kernel ---- */
#define CONFIG_NET_MEDIATEK_SOC_WED 1
#define ETH_ALEN 6
#define BIT(n) (1u << (n))
#define BIT_ULL(n) (1ull << (n))
#define GENMASK(h, l) (((1ull << ((h) - (l) + 1)) - 1) << (l))
#define DIV_ROUND_UP(a, b) (((a) + (b) - 1) / (b))
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
/* random.c puts another CPU into these */
#ifndef READ_ONCE
#define READ_ONCE(x) (x)
#define WRITE_ONCE(x, v) ((x) = (v))
#define atomic_inc(a) ((a)->counter++)
#define smp_mb nothing
#define mutex_lock nothing
#define mutex_unlock nothing
#define spin_lock_bh nothing
#endif
typedef struct { int counter; } atomic_t;
#define atomic_read(a) ((a)->counter)
#define __rcu
#define __ffs64(x) __builtin_ctzll(x)
#define container_of(p, t, m) ((t *)((char *)(p) - offsetof(t, m)))
#define rcu_dereference(p) (p)
#define rcu_access_pointer(p) (p)
#define rcu_dereference_protected(p, c) (p)
#define rcu_assign_pointer(p, v) ((p) = (v))
#define nothing(...) do {} while (0)
#define rcu_read_lock nothing
#define rcu_read_unlock nothing
#define synchronize_net nothing
#define synchronize_rcu nothing
#define lockdep_assert_wiphy nothing
#define spin_unlock_bh nothing
#define wake_up nothing
#define cancel_delayed_work_sync nothing
#define WARN_ON(x) ({ bool __c = !!(x); if (__c) bad("WARN_ON(" #x ")"); __c; })
#define WARN_ON_ONCE WARN_ON
#define EXPORT_SYMBOL_GPL(x)
#ifndef dev_err
#define dev_err(d, f, ...) printf("      dev_err: " f, ##__VA_ARGS__)
#endif
#define dev_info_once(d, f, ...) nothing()

#define ERR_PTR(e) ((void *)(long)(e))
#define PTR_ERR(p) ((int)(long)(p))
#define IS_ERR(p) ((unsigned long)(p) >= (unsigned long)-4095)
#define FIELD_PREP(mask, v) (v)

static void bad(const char *what);
static unsigned long jiffies;
static time64_t uptime = 1000;	/* seconds, the test moves it on */
#define ktime_get_boottime_seconds() (uptime)
#define ktime_get_boottime_ns() ((u64)uptime * 1000 * 1000 * 1000)
struct work_struct { int unused; };
struct sk_buff { int len; };
#define dev_kfree_skb nothing

static bool test_bit(int i, const unsigned long *m) { return m[i / 64] >> (i % 64) & 1; }
static void set_bit(int i, unsigned long *m) { m[i / 64] |= 1ul << (i % 64); }
static void clear_bit(int i, unsigned long *m) { m[i / 64] &= ~(1ul << (i % 64)); }
static bool ether_addr_equal(const u8 *a, const u8 *b) { return !memcmp(a, b, 6); }
static void ether_addr_copy(u8 *a, const u8 *b) { memcpy(a, b, 6); }
static bool is_zero_ether_addr(const u8 *a) { return !memcmp(a, "\0\0\0\0\0", 6); }

static u32 jhash(const void *key, u32 len, u32 hash)
{
	for (const u8 *p = key; len--; p++)
		hash = (hash ^ *p) * 16777619;
	return hash;
}

struct list_head { struct list_head *next, *prev; };
static void INIT_LIST_HEAD(struct list_head *l) { l->next = l->prev = l; }
static bool list_empty(const struct list_head *l) { return !l->next || l->next == l; }
static void list_del_init(struct list_head *l)
{
	l->next->prev = l->prev;
	l->prev->next = l->next;
	INIT_LIST_HEAD(l);
}
static void list_add_tail(struct list_head *new, struct list_head *l)
{
	new->prev = l->prev;
	new->next = l;
	l->prev->next = new;
	l->prev = new;
}
static void list_splice_init(struct list_head *from, struct list_head *to)
{
	while (!list_empty(from)) {
		struct list_head *first = from->next;

		list_del_init(first);
		list_add_tail(first, to);
	}
}
#define LIST_HEAD(l) struct list_head l = { &l, &l }
#define list_first_entry(l, t, m) container_of((l)->next, t, m)
#define list_for_each_entry_safe(p, n, l, m) for (n = p = NULL; n; )

/* ---- mac80211 ---- */
enum ieee80211_sta_state {
	IEEE80211_STA_NOTEXIST, IEEE80211_STA_NONE, IEEE80211_STA_AUTH,
	IEEE80211_STA_ASSOC, IEEE80211_STA_AUTHORIZED,
};
enum nl80211_iftype {
	NL80211_IFTYPE_ADHOC, NL80211_IFTYPE_STATION, NL80211_IFTYPE_AP,
	NL80211_IFTYPE_MONITOR, NL80211_IFTYPE_MESH_POINT,
};
enum set_key_cmd { SET_KEY, DISABLE_KEY };
enum ieee80211_reconfig_type { IEEE80211_RECONFIG_TYPE_RESTART };
enum {
	WLAN_CIPHER_SUITE_WEP40, WLAN_CIPHER_SUITE_WEP104, WLAN_CIPHER_SUITE_TKIP,
	WLAN_CIPHER_SUITE_CCMP, WLAN_CIPHER_SUITE_CCMP_256, WLAN_CIPHER_SUITE_GCMP,
	WLAN_CIPHER_SUITE_GCMP_256, WLAN_CIPHER_SUITE_SMS4, WLAN_CIPHER_SUITE_AES_CMAC,
};
#define IEEE80211_KEY_FLAG_PAIRWISE BIT(0)
#define IEEE80211_KEY_FLAG_GENERATE_MMIE BIT(1)
#define IEEE80211_OFFLOAD_ENCAP_4ADDR BIT(1)
#define IEEE80211_IFACE_SKIP_SDATA_NOT_IN_DRIVER 0
#define IEEE80211_NUM_TIDS 16
enum {
	BSS_CHANGED_ASSOC = BIT(0), BSS_CHANGED_ERP_CTS_PROT = BIT(1),
	BSS_CHANGED_ERP_SLOT = BIT(2), BSS_CHANGED_HT = BIT(3),
	BSS_CHANGED_BSSID = BIT(4), BSS_CHANGED_BEACON = BIT(5),
	BSS_CHANGED_BEACON_ENABLED = BIT(6), BSS_CHANGED_QOS = BIT(7),
	BSS_CHANGED_HE_OBSS_PD = BIT(8), BSS_CHANGED_HE_BSS_COLOR = BIT(9),
	BSS_CHANGED_FILS_DISCOVERY = BIT(10), BSS_CHANGED_UNSOL_BCAST_PROBE_RESP = BIT(11),
};
#define BSS_CHANGED_ALL 0xffe	/* but not ASSOC, that is for a client */
enum ieee80211_ampdu_mlme_action {
	IEEE80211_AMPDU_RX_START, IEEE80211_AMPDU_RX_STOP, IEEE80211_AMPDU_TX_START,
	IEEE80211_AMPDU_TX_STOP_CONT, IEEE80211_AMPDU_TX_STOP_FLUSH,
	IEEE80211_AMPDU_TX_STOP_FLUSH_CONT, IEEE80211_AMPDU_TX_OPERATIONAL,
};
#define IEEE80211_AMPDU_TX_START_IMMEDIATE 1
#define IEEE80211_RC_SUPP_RATES_CHANGED BIT(0)
#define IEEE80211_RC_NSS_CHANGED BIT(1)
#define IEEE80211_RC_BW_CHANGED BIT(2)
#define IEEE80211_RC_SMPS_CHANGED BIT(3)
#define NL80211_TX_POWER_AUTOMATIC 0
#define NL80211_BAND_2GHZ 0

struct ieee80211_bss_conf {
	u8 bssid[ETH_ALEN];
	bool enable_beacon, nontransmitted, csa_active, use_cts_prot, use_short_slot;
	int ht_operation_mode, he_obss_pd, he_bss_color;
};
typedef struct { int64_t counter; } atomic64_t;
#define atomic64_read(a) ((a)->counter)
#define atomic64_set(a, v) ((a)->counter = (v))
#define max_t(t, a, b) ((t)(a) > (t)(b) ? (t)(a) : (t)(b))
struct ieee80211_key_conf {
	int cipher, keyidx, flags;
	atomic64_t tx_pn;
	int serial;	/* for the test */
	bool up;	/* for the test */
};
struct ieee80211_hw { void *priv; struct wiphy *wiphy; };
struct ieee80211_txq { char drv_priv[16] __attribute__((aligned(8))); };
struct ieee80211_sta {
	u8 addr[ETH_ALEN];
	bool tdls;
	struct { struct { int type; short power; } txpwr; } deflink;
	struct ieee80211_txq *txq[IEEE80211_NUM_TIDS + 1];
	char drv_priv[1024] __attribute__((aligned(8)));
};
struct ieee80211_vif {
	int type;
	u8 addr[ETH_ALEN];
	struct ieee80211_bss_conf bss_conf;
	struct { u8 ssid[32]; size_t ssid_len; bool assoc; } cfg;
	struct ieee80211_txq *txq;
	u32 offload_flags;
	char drv_priv[1024] __attribute__((aligned(8)));
};
struct ieee80211_ampdu_params {
	enum ieee80211_ampdu_mlme_action action;
	struct ieee80211_sta *sta;
	u16 tid, ssn, buf_size;
	bool amsdu;
};
struct ieee80211_mutable_offsets { int unused; };
struct ieee80211_tx_info { int hw_queue; };
#define IEEE80211_SKB_CB(skb) ((struct ieee80211_tx_info *)(skb))
#define ieee80211_beacon_get_template(...) ((struct sk_buff *)NULL)
#define ieee80211_stop_tx_ba_cb_irqsafe nothing

struct ieee80211_local;
struct ieee80211_sub_if_data {
	struct ieee80211_local *local;
	bool up;
	struct ieee80211_vif vif;
};
struct sta_info {
	struct sta_info *next;
	bool uploaded;
	enum ieee80211_sta_state sta_state;
	struct ieee80211_sub_if_data *sdata;
	struct ieee80211_key_conf *key;
	struct ieee80211_txq txq;	/* for the test: one for all */
	int serial;			/* for the test */
	struct ieee80211_sta sta;
};
struct ieee80211_local {
	struct ieee80211_hw hw;
	bool restart;
	struct { struct sta_info *first; } sta_list;
};
#define list_for_each_entry(s, l, m) for (s = (l)->first; s; s = s->next)
#define ieee80211_sta_scs_reconfig nothing
#define ieee80211_sta_epcs_reconfig nothing
#define ieee80211_btwt_sta_reconfig nothing
#define ieee80211_wake_queues nothing
#define ieee80211_stop_queues nothing
#define ieee80211_queue_delayed_work nothing
#define cfg80211_background_cac_abort nothing
#define wiphy_lock nothing
#define wiphy_unlock nothing
#define ieee80211_iterate_active_interfaces_atomic nothing

int drv_sta_state(struct ieee80211_local *local, struct ieee80211_sub_if_data *sdata,
		  struct sta_info *sta, enum ieee80211_sta_state old_state,
		  enum ieee80211_sta_state new_state);
void ieee80211_restart_hw(struct ieee80211_hw *hw);
struct ieee80211_sta *ieee80211_find_sta_by_ifaddr(struct ieee80211_hw *hw,
						   const u8 *addr, const u8 *local);
void ieee80211_iterate_active_interfaces(struct ieee80211_hw *hw, u32 flags,
	void (*iterator)(void *, u8 *, struct ieee80211_vif *), void *data);

enum { DEV_PATH_MTK_WDMA = 7 };
struct net_device { int unused; };
struct net_device_path_ctx { struct net_device *dev; };
struct net_device_path {
	int type;
	struct net_device *dev;
	struct { u8 wdma_idx, queue; u16 wcid; u8 bss; } mtk_wdma;
};

/* ---- mt76 ---- */
#define MT76_N_WCIDS 1088
#define MT76_WED_WDS_MIN 256
#define MT76_WED_WDS_MAX 272
#define MT7915_MAX_INTERFACES 19
#define MT7915_WTBL_STA 524
#define MT_BAND1 1
#define MT_WCID_TX_INFO_SET BIT(31)
#define MT_DRV_KEEP_REPLAYED_STA BIT(8)
#define MT_WTBL_UPDATE_ADM_COUNT_CLEAR 0
#define WTBL_SET 1
#define MT7915_WATCHDOG_TIME 0
#define MCU_EXT_CMD(x) 0
#define MT7915_MCU_CMD_BCN_TEMPLATE 0
#define MT7915_MAX_BSS_OFFLOAD_SIZE 0
#define MT7915_MAX_BEACON_SIZE 0
#define VOW_DRR_CTRL_STA_ALL 0
enum {
	MT_WCID_FLAG_CHECK_PS, MT_WCID_FLAG_PS, MT_WCID_FLAG_4ADDR,
	MT_WCID_FLAG_HDR_TRANS, MT_WCID_FLAG_TDLS_PEER,
};
enum { MT76_STATE_RUNNING, MT76_RESET, MT76_MCU_RESET };
enum { CONN_STATE_DISCONNECT, CONN_STATE_CONNECT, CONN_STATE_PORT_SECURE };
enum { HW_BSSID_0, HW_BSSID_1, HW_BSSID_2, HW_BSSID_3, EXT_BSSID_1 = 16, EXT_BSSID_MAX = 31 };
enum mt76_sta_event {
	MT76_STA_EVENT_ASSOC, MT76_STA_EVENT_AUTHORIZE, MT76_STA_EVENT_DISASSOC,
};

struct mtk_wed_device { bool active, running; int wdma_idx, version; };
#define mtk_wed_device_active(w) ((w)->active)
#define mtk_wed_device_wcid_flush(w, n) wed_wcid_flush(n)
int wed_wcid_flush(u16 wcid);

struct mt76_wcid {
	void *aggr[IEEE80211_NUM_TIDS];
	unsigned long flags, ampdu_state;
	int rssi;
	u16 idx, reset_count;
	u8 hw_key_idx, hw_key_idx2, sta:1, sta_disabled:1, phy_idx:2;
	u32 tx_info;
	struct list_head poll_list;
	bool wed_path, wed_key;
	bool wed_used;			/* before 2026-12-27 */
	atomic_t wed_paths;
	int wed_flushed;
	int added;			/* for the test: after which reset */
};
struct mt76_dev;
struct mt76_phy {
	struct mt76_dev *dev;
	void *priv;
	struct ieee80211_hw *hw;
	unsigned long state;
	int band_idx, num_sta, mac_work;
	struct { struct { int band; } *chan; } chandef;
};
struct mt76_driver_ops {
	u32 drv_flags;
	int (*sta_add)(struct mt76_dev *, struct ieee80211_vif *, struct ieee80211_sta *);
	int (*sta_event)(struct mt76_dev *, struct ieee80211_vif *, struct ieee80211_sta *,
			 enum mt76_sta_event);
	void (*sta_remove)(struct mt76_dev *, struct ieee80211_vif *, struct ieee80211_sta *);
};
struct mt76_dev {
	struct mt76_phy phy, *phys[2];
	struct ieee80211_hw *hw;
	const struct mt76_driver_ops *drv;
	void *dev;
	struct { int wait; } mcu;
	int mutex, status_lock, sta_poll_lock;
	struct list_head wcid_list, sta_poll_list;
	u32 wcid_mask[DIV_ROUND_UP(MT76_N_WCIDS, 32)];
	u16 reset_count;
	u64 vif_mask;
	struct mt76_wcid global_wcid, *wcid[MT76_N_WCIDS];
	struct { struct mtk_wed_device wed; } mmio;
};
struct mt76_vif_link {
	u8 idx, omac_idx, band_idx, wmm_idx, cipher;
	struct mt76_wcid *wcid;
	int rx_group_pn;
};
struct mt76_txq { u16 wcid; bool aggr, send_bar; };
struct tlv { int unused; };
struct bss_info_bcn { int enable; };

struct mt7915_dev;
struct mt7915_phy {
	struct mt76_phy *mt76;
	struct mt7915_dev *dev;
	struct ieee80211_vif *monitor_vif;
	u64 omac_mask;
	bool wed_hold;
	int slottime;
};
struct mt7915_twt_flow { struct list_head list; int id; };
struct mt7915_sta {
	struct mt76_wcid wcid;
	struct mt7915_vif *vif;
	struct list_head rc_list;
	u32 changed;
	u16 airtime_weight;
	int avg_ack_signal;
	unsigned long jiffies;
	u8 conn_state;
	struct mt7915_sta *rx_off_owner;
	struct { u8 flowid_mask; struct mt7915_twt_flow flow[8]; } twt;
};
struct mt7915_vif {
	struct mt76_vif_link mt76;
	struct mt7915_sta sta;
	struct mt7915_phy *phy;
	bool wed_crypto;
	int cap, cntdwn;
};
struct mt7915_dev {
	union { struct mt76_dev mt76; struct mt76_phy mphy; };
	struct mt7915_phy phy, *rdd2_phy;
	struct { bool hw_full_reset; } recovery;
	bool dbdc_support;
	struct work_struct rc_work;
	struct list_head sta_rc_list;
	struct { struct mt7915_twt_flow *first; } twt_list;
	struct { int table_mask, n_agrt; } twt;
	unsigned long wed_wcid_used[4];
	u8 wed_wcid_addr[256][ETH_ALEN];	/* before 2026-12-27 */
	struct mt7915_wcid_owner {
		u8 sta[ETH_ALEN], bss[ETH_ALEN];
		u32 ssid_hash;
		time64_t hold;
	} wed_wcid_owner[256];
};

_Static_assert(sizeof(struct mt7915_sta) <= sizeof(((struct ieee80211_sta *)0)->drv_priv), "");
_Static_assert(sizeof(struct mt7915_vif) <= sizeof(((struct ieee80211_vif *)0)->drv_priv), "");

static bool is_mt7915(struct mt76_dev *dev) { return false; }
static int mt7915_wtbl_size(struct mt7915_dev *dev) { return 544; }
static bool mt7915_wed_is_v1(struct mt7915_dev *dev)
{
	return dev->mt76.mmio.wed.active && dev->mt76.mmio.wed.version == 1;
}
static void mt76_wcid_mask_set(u32 *m, int i) { m[i / 32] |= BIT(i % 32); }
static void mt76_wcid_mask_clear(u32 *m, int i) { m[i / 32] &= ~BIT(i % 32); }
int __mt76_wcid_alloc(u32 *mask, int min, int size);
static int mt76_wcid_alloc(u32 *mask, int size) { return __mt76_wcid_alloc(mask, 0, size); }
static struct mt7915_phy *mt7915_hw_phy(struct ieee80211_hw *hw)
{
	return ((struct mt76_phy *)hw->priv)->priv;
}
static struct mt7915_dev *mt7915_hw_dev(struct ieee80211_hw *hw) { return mt7915_hw_phy(hw)->dev; }
static struct mt76_phy *mt76_vif_phy(struct ieee80211_hw *hw, struct ieee80211_vif *vif)
{
	return hw->priv;
}
#define mt76_hw(d) ((d)->mphy.hw)
static struct mt7915_phy *mt7915_ext_phy(struct mt7915_dev *dev)
{
	return dev->mt76.phys[MT_BAND1] ? dev->mt76.phys[MT_BAND1]->priv : NULL;
}
static void mt76_wcid_init(struct mt76_wcid *wcid, u8 band_idx)
{
	wcid->hw_key_idx = -1;
	wcid->phy_idx = band_idx;
	INIT_LIST_HEAD(&wcid->poll_list);
}
static void mt76_reset_phy(struct mt76_phy *phy)
{
	if (phy)
		phy->num_sta = 0;
}
#define mt76_abort_scan nothing
#define mt76_testmode_reset nothing
#define mt76_cntdwn_clear nothing
#define mt76_cntdwn_type(info) ((info)->csa_active)
#define mt76_rx_aggr_start nothing
#define mt76_rx_aggr_stop nothing
#define mt76_wcid_cleanup nothing
#define mt76_sta_txq_wcid_set nothing
#define mt76_wcid_rx_group_pn_set nothing
#define mt76_wcid_key_setup nothing
#define mt76_connac_mcu_set_pm nothing
#define mt76_connac_mcu_get_cipher(c) ((c) + 1)
#define ewma_signal_init nothing
#define ewma_avg_signal_init nothing
#define mt7915_mcu_set_mac nothing
#define mt7915_init_bitrate_mask nothing
#define mt7915_mac_wtbl_update nothing
#define mt7915_mac_sta_wtbl_set nothing
#define mt7915_sta_vow_init nothing
#define mt7915_mcu_set_vow_band nothing
#define mt7915_mac_twt_teardown_flow nothing
#define mt7915_rx_restore_other_sta nothing
#define mt7915_rx_off_other_sta nothing
#define mt7915_vif_check_caps nothing
#define mt7915_mac_set_timing nothing

/* What goes to the chip with the number of a client or a network. The test looks
 * whose number that is.
 */
static void command(const struct mt76_wcid *wcid, const char *what);
#define COMMAND(w, what) ({ command(w, what); 0; })
#define VIF_COMMAND(v, what) COMMAND(&((struct mt7915_vif *)(v)->drv_priv)->sta.wcid, what)
#define STA_COMMAND(s, what) COMMAND((struct mt76_wcid *)(s)->drv_priv, what)
#define mt7915_mcu_add_rate_ctrl(d, v, s, w, c) ((void)(v), COMMAND(w, "rates"))
#define mt7915_mcu_add_smps(d, v, s) STA_COMMAND(s, "power save")
#define mt7915_mcu_add_rx_ba(d, p, e) STA_COMMAND((p)->sta, "block-ack, receive")
#define mt7915_mcu_add_tx_ba(d, p, e) STA_COMMAND((p)->sta, "block-ack, send")
#define mt7915_mcu_set_vow_drr_ctrl(d, m, c, w) COMMAND(&(m)->wcid, "airtime")
#define mt7915_mcu_set_txpower_frame_min(p, v) 0
#define mt7915_mcu_set_txpower_frame(p, v, s, t) ((void)(t), STA_COMMAND(s, "power"))
#define mt7915_mcu_update_bss_rfch(p, v) VIF_COMMAND(v, "channel")
#define mt7915_mcu_set_protection(p, v, m, c) VIF_COMMAND(v, "protection")
#define mt7915_mcu_set_tx(d, v) VIF_COMMAND(v, "queues")
#define mt7915_mcu_add_obss_spr(p, v, i) VIF_COMMAND(v, "spatial reuse")
#define mt7915_update_bss_color(h, v, c) VIF_COMMAND(v, "colour")
#define mt7915_mcu_add_inband_discov(d, v, c) VIF_COMMAND(v, "discovery")
/* mt7915_mcu_add_beacon() is the real one up to here. The error ends it */
#define mt7915_mcu_beacon_cntdwn_prepare(d, h, v, en, t) true
#define __mt76_connac_mcu_alloc_sta_req(d, v, w, len) \
	(VIF_COMMAND(vif, "beacon"), (struct sk_buff *)ERR_PTR(-ENOMEM))
#define mt76_connac_mcu_add_tlv(...) ((struct tlv *)NULL)
#define mt7915_mcu_beacon_cntdwn(...) true
#define mt7915_mcu_beacon_mbss nothing
#define mt7915_mcu_beacon_cont nothing
struct sk_buff *mt7915_mcu_wtbl_pn_req(struct mt7915_dev *dev, struct mt76_wcid *wcid,
				       int op, u64 pn);
int mt76_mcu_skb_send_msg(struct mt76_dev *dev, struct sk_buff *skb, int cmd, bool wait);
int mt7915_mcu_add_beacon(struct ieee80211_hw *hw, struct ieee80211_vif *vif, int en, u32 changed);
void mt7915_wcid_hold(struct mt7915_dev *dev, int idx);
int mt7915_mac_restart(struct mt7915_dev *dev);

void ieee80211_iter_keys_rcu(struct ieee80211_hw *hw, struct ieee80211_vif *vif,
	void (*iter)(struct ieee80211_hw *, struct ieee80211_vif *, struct ieee80211_sta *,
		     struct ieee80211_key_conf *, void *), void *data);
/* the steps before and after the chip is reset are in tests/wed-driver/reset.c, and so
 * is a chip that does not answer any more
 */
#define mt7915_mac_chip_lost(dev, why) false
#define mt7915_chip_is_lost(dev) false
static inline int mtk_wed_device_chip_reset(struct mtk_wed_device *w, bool done) { return 0; }
#define mt7915_wed_reset_step nothing
int mt7915_mcu_add_dev_info(struct mt7915_phy *phy, struct ieee80211_vif *vif, bool enable);
int mt7915_mcu_add_bss_info(struct mt7915_phy *phy, struct ieee80211_vif *vif, int enable);
int mt7915_mcu_add_sta(struct mt7915_dev *dev, struct ieee80211_vif *vif,
		       struct ieee80211_sta *sta, int conn_state, bool newly);
int mt76_connac_mcu_add_key(struct mt76_dev *dev, struct ieee80211_vif *vif, void *conf,
			    struct ieee80211_key_conf *key, int cmd, struct mt76_wcid *wcid,
			    enum set_key_cmd set);
int mt76_wed_wcid_flush(struct mt76_dev *dev, struct mt76_wcid *wcid);
int __mt76_wed_wcid_flush(struct mt76_dev *dev, struct mt76_wcid *wcid);
