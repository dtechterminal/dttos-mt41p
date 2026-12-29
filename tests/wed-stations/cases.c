// SPDX-License-Identifier: GPL-2.0-only
/*
 * Flows in hardware to WiFi clients, and what happens to them when a client
 * leaves, moves, loses its key, or when the chip is reset. See run.sh.
 *
 * The functions of mt76 and mac80211 in real.c are the real ones. They are called
 * in the order in which mac80211 and hostapd call them. Made up are
 * - the chip: a record for each number, with the client, its network and its key,
 * - the packet engine: a list of entries with the number of a client. Its flush
 *   takes out the ones with this number, as airoha_ppe_wdma_flush() does.
 */
#include "stub.h"
#include "real.c"

#define NUMBERS MT76_N_WCIDS
#define FLOWS 8
#define IFACES 3	/* 2.4 GHz, 5 GHz, and a guest network on 2.4 GHz */

static struct mt7915_dev dev;
static struct mt76_phy phy5;
static struct mt7915_phy phy5_7915;
static struct ieee80211_local band[2];
static struct ieee80211_sub_if_data iface[IFACES];
static struct net_device netdev;

static struct record {
	bool there, key, group_key;
	u8 addr[ETH_ALEN], bss[ETH_ALEN];
	u64 pn;		/* of the last frame with this key */
} chip[NUMBERS];
/* the packet number: it cannot be sent, or the firmware does not answer */
static bool key_fails, pn_fails, pn_lost;
static bool reset_queued;
static int pn_commands;
static struct { struct mt76_wcid *wcid; u64 pn; } pn_req;
static int resets, commands;

static struct flow {
	bool there;
	u16 number;
	struct sta_info *to;
} ppe[FLOWS];
static int flushes;
static bool flush_fails;	/* the entries stay */

static const char *title;
static int failures, before;

/* ---- results ---- */
static void bad(const char *what)
{
	static char said[16][160];
	static const char *said_for;
	static int n;
	int i;

	failures++;
	/* the same again in the same case says nothing new */
	if (said_for != title)
		n = 0;
	said_for = title;
	for (i = 0; i < n; i++)
		if (!strcmp(said[i], what))
			return;
	if (n < 16)
		snprintf(said[n++], sizeof(said[0]), "%s", what);
	printf("BAD   %s: %s\n", title, what);
}

static void check(const char *what, bool good)
{
	if (!good)
		bad(what);
}

static void begin(const char *what)
{
	title = what;
	before = failures;
}

static void end(void)
{
	if (failures == before)
		printf("ok    %s\n", title);
}

/* ---- the chip ---- */
static void chip_record(u16 number, const u8 *addr, const u8 *bss, int conn_state, bool newly)
{
	struct record *r = &chip[number];

	if (conn_state == CONN_STATE_DISCONNECT) {
		memset(r, 0, sizeof(*r));
		return;
	}
	if (!r->there && !newly)
		return;
	if (memcmp(r->addr, addr, ETH_ALEN) || memcmp(r->bss, bss, ETH_ALEN))
		memset(r, 0, sizeof(*r));
	r->there = true;
	memcpy(r->addr, addr, ETH_ALEN);
	memcpy(r->bss, bss, ETH_ALEN);
}

/* Everything that names a client or a network by its number. After a reset the old
 * number may be somebody else's.
 */
static void command(const struct mt76_wcid *wcid, const char *what)
{
	char text[96];

	commands++;
	if (wcid->added == resets)
		return;
	snprintf(text, sizeof(text), "\"%s\" goes to a number from BEFORE THE RESET", what);
	bad(text);
}

int mt7915_mcu_add_sta(struct mt7915_dev *d, struct ieee80211_vif *vif,
		       struct ieee80211_sta *sta, int conn_state, bool newly)
{
	struct mt7915_vif *mvif = (struct mt7915_vif *)vif->drv_priv;
	struct mt76_wcid *wcid = sta ? (struct mt76_wcid *)sta->drv_priv : &mvif->sta.wcid;

	command(wcid, "record");
	chip_record(wcid->idx, sta ? sta->addr : vif->addr, vif->addr, conn_state, newly);
	return 0;
}

int mt7915_mcu_add_dev_info(struct mt7915_phy *phy, struct ieee80211_vif *vif, bool enable)
{
	return VIF_COMMAND(vif, "interface");
}

int mt7915_mcu_add_bss_info(struct mt7915_phy *phy, struct ieee80211_vif *vif, int enable)
{
	return VIF_COMMAND(vif, "network");
}

int mt76_connac_mcu_add_key(struct mt76_dev *d, struct ieee80211_vif *vif, void *conf,
			    struct ieee80211_key_conf *key, int cmd, struct mt76_wcid *wcid,
			    enum set_key_cmd set)
{
	command(wcid, "key");
	if (key_fails)
		return -ETIMEDOUT;
	chip[wcid->idx].key = true;
	chip[wcid->idx].group_key = !(key->flags & IEEE80211_KEY_FLAG_PAIRWISE);
	return 0;
}

struct sk_buff *mt7915_mcu_wtbl_pn_req(struct mt7915_dev *d, struct mt76_wcid *wcid,
				       int op, u64 pn)
{
	pn_req.wcid = wcid;
	pn_req.pn = pn;
	return (struct sk_buff *)&pn_req;
}

int mt76_mcu_skb_send_msg(struct mt76_dev *d, struct sk_buff *skb, int cmd, bool wait)
{
	assert(skb == (struct sk_buff *)&pn_req);
	command(pn_req.wcid, "packet number");
	pn_commands++;
	if (pn_fails)
		return -ENOMEM;
	if (pn_lost && wait) {
		/* mt7915_mcu_parse_response() */
		reset_queued = true;
		return -ETIMEDOUT;
	}
	if (!pn_lost)
		chip[pn_req.wcid->idx].pn = pn_req.pn;
	return 0;
}

/* ---- the packet engine ---- */
int wed_wcid_flush(u16 number)
{
	int i;

	flushes++;
	if (flush_fails && number != 0xffff)
		return -ETIMEDOUT;
	for (i = 0; i < FLOWS; i++)
		if (number == 0xffff || ppe[i].number == number)
			ppe[i].there = false;
	return 0;
}

static u16 number(struct sta_info *s)
{
	return ((struct mt76_wcid *)s->sta.drv_priv)->idx;
}

/* what the next packet of each flow would do */
static void traffic(const char *when)
{
	char text[160];
	int i;

	for (i = 0; i < FLOWS; i++) {
		struct flow *f = &ppe[i];
		struct record *r = &chip[f->number];
		const char *what;

		if (!f->there || flush_fails)
			continue;
		if (!r->there)
			what = "to a number without a record in the chip";
		else if (memcmp(r->addr, f->to->sta.addr, ETH_ALEN))
			what = "to ANOTHER CLIENT";
		else if (memcmp(r->bss, f->to->sdata->vif.addr, ETH_ALEN))
			what = "with the key of ANOTHER NETWORK";
		else if (f->to->key && !r->key)
			what = "WITHOUT A KEY";
		else
			continue;
		snprintf(text, sizeof(text), "%s, the hardware sends %s (number %d)",
			 when, what, f->number);
		bad(text);
	}
}

/* The kernel offers a flow to this client. Returns whether it is in hardware now */
static bool offer(struct sta_info *s)
{
#ifdef HAVE_WED_V1
	struct net_device_path_ctx ctx = { &netdev };
	struct net_device_path path = {};
	int i;

	if (!s->uploaded ||
	    mt7915_net_fill_forward_path(&s->sdata->local->hw, &s->sdata->vif, &s->sta, &ctx, &path))
		return false;
	for (i = 0; i < FLOWS - 1 && ppe[i].there; i++)
		;
	ppe[i] = (struct flow){ true, path.mtk_wdma.wcid, s };
#endif
	return true;
}

static bool in_hardware(struct sta_info *s)
{
	int i;

	for (i = 0; i < FLOWS; i++)
		if (ppe[i].there && ppe[i].to == s)
			return true;
	return false;
}

/* Clients that are offered after every step of a reset. No path may come of it
 * before their band is back, or, if sooner is allowed, before the chip can use it.
 */
static struct sta_info *watched[2];
static bool sooner;
static bool no_encryption;	/* on 5 GHz */

static void step(const char *when)
{
	int i;

	for (i = 0; i < 2; i++)
		if (watched[i] && offer(watched[i]) && !sooner)
			bad(when);
	traffic(when);
}

/* ---- mac80211 ---- */
int drv_sta_state(struct ieee80211_local *local, struct ieee80211_sub_if_data *sdata,
		  struct sta_info *sta, enum ieee80211_sta_state old_state,
		  enum ieee80211_sta_state new_state)
{
	int ret;

	if (old_state == IEEE80211_STA_NOTEXIST)
		((struct mt76_wcid *)sta->sta.drv_priv)->added = resets;
	ret = mt76_sta_state(&local->hw, &sdata->vif, &sta->sta, old_state, new_state);
	step("a path while the stations are added");
	return ret;
}

void ieee80211_restart_hw(struct ieee80211_hw *hw)
{
	container_of(hw, struct ieee80211_local, hw)->restart = true;
}

struct ieee80211_sta *ieee80211_find_sta_by_ifaddr(struct ieee80211_hw *hw,
						   const u8 *addr, const u8 *local)
{
	struct sta_info *s;

	list_for_each_entry(s, &container_of(hw, struct ieee80211_local, hw)->sta_list, list)
		if (s->uploaded && ether_addr_equal(s->sta.addr, addr) &&
		    ether_addr_equal(s->sdata->vif.addr, local))
			return &s->sta;
	return NULL;
}

void ieee80211_iterate_active_interfaces(struct ieee80211_hw *hw, u32 flags,
	void (*iterator)(void *, u8 *, struct ieee80211_vif *), void *data)
{
	int i;

	for (i = 0; i < IFACES; i++)
		if (iface[i].up && &iface[i].local->hw == hw)
			iterator(data, iface[i].vif.addr, &iface[i].vif);
}

static struct ieee80211_key_conf group;

void ieee80211_iter_keys_rcu(struct ieee80211_hw *hw, struct ieee80211_vif *vif,
	void (*iter)(struct ieee80211_hw *, struct ieee80211_vif *, struct ieee80211_sta *,
		     struct ieee80211_key_conf *, void *), void *data)
{
	struct ieee80211_local *local = container_of(hw, struct ieee80211_local, hw);
	struct sta_info *s;
	int i;

	for (i = 0; i < IFACES; i++)
		if (iface[i].up && iface[i].local == local)
			iter(hw, &iface[i].vif, NULL, &group, data);
	list_for_each_entry(s, &local->sta_list, list)
		if (s->key)
			iter(hw, &s->sdata->vif, &s->sta, s->key, data);
}

static void move(struct sta_info *s, enum ieee80211_sta_state to)
{
	while (s->sta_state != to) {
		int next = s->sta_state < to ? s->sta_state + 1 : s->sta_state - 1;

		check("a change of state fails",
		      !drv_sta_state(s->sdata->local, s->sdata, s, s->sta_state, next));
		s->sta_state = next;
	}
}

static int set_key(struct sta_info *s, enum set_key_cmd cmd, struct ieee80211_key_conf *key)
{
	return mt7915_set_key(&s->sdata->local->hw, cmd, &s->sdata->vif, &s->sta, key);
}

static struct ieee80211_key_conf ccmp = {
	WLAN_CIPHER_SUITE_CCMP, 0, IEEE80211_KEY_FLAG_PAIRWISE,
}, wep = {
	WLAN_CIPHER_SUITE_WEP40, 0, IEEE80211_KEY_FLAG_PAIRWISE,
}, group = { WLAN_CIPHER_SUITE_CCMP, 1, 0 };

static struct sta_info *all[128];
static int num_all;

/* A client joins, up to the state in which hostapd gives it its key */
static struct sta_info *associate(int net, u8 last)
{
	struct ieee80211_local *local = iface[net].local;
	struct sta_info *s = calloc(1, sizeof(*s)), **p;

	all[num_all++] = s;
	s->sdata = &iface[net];
	s->sta.txq[0] = &s->txq;
	memcpy(s->sta.addr, (u8 []){ 2, 0, 0, 0, 0, last }, ETH_ALEN);
	move(s, IEEE80211_STA_NONE);
	s->uploaded = true;
	for (p = &local->sta_list.first; *p; p = &(*p)->next)
		;
	*p = s;
	move(s, IEEE80211_STA_ASSOC);
	return s;
}

static struct sta_info *join(int net, u8 last)
{
	struct sta_info *s = associate(net, last);

	s->key = &ccmp;
	check("the key is not taken", !set_key(s, SET_KEY, s->key));
	move(s, IEEE80211_STA_AUTHORIZED);
	return s;
}

/* __sta_info_destroy_part1() and _part2() */
static void leave(struct sta_info *s)
{
	struct ieee80211_local *local = s->sdata->local;
	struct sta_info **p;

	for (p = &local->sta_list.first; *p != s; p = &(*p)->next)
		;
	*p = s->next;
	mt76_sta_pre_rcu_remove(&local->hw, &s->sdata->vif, &s->sta);
	if (s->sta_state == IEEE80211_STA_AUTHORIZED)
		move(s, IEEE80211_STA_ASSOC);
	if (s->key)
		set_key(s, DISABLE_KEY, s->key);
	s->key = NULL;
	traffic("the client leaves");
	move(s, IEEE80211_STA_NOTEXIST);
	s->uploaded = false;
	check("its flow is still in hardware", flush_fails || !in_hardware(s));
}

static struct mt7915_vif *vif_of(int net)
{
	return (struct mt7915_vif *)iface[net].vif.drv_priv;
}

static void add_interface(int net)
{
	vif_of(net)->sta.wcid.added = resets;
	check("an interface cannot be added",
	      !mt7915_add_interface(&iface[net].local->hw, &iface[net].vif));
}

static int group_key(int net, enum set_key_cmd cmd)
{
	return mt7915_set_key(&iface[net].local->hw, cmd, &iface[net].vif, NULL, &group);
}

/* the beacon, the network, and all that mac80211 may change in it */
static void network(int net)
{
	iface[net].vif.bss_conf.enable_beacon = true;
	check("a network cannot be started",
	      !mt7915_start_ap(&iface[net].local->hw, &iface[net].vif, NULL));
	mt7915_bss_info_changed(&iface[net].local->hw, &iface[net].vif,
				&iface[net].vif.bss_conf, BSS_CHANGED_ALL);
}

static int block_ack(struct sta_info *s, enum ieee80211_ampdu_mlme_action action)
{
	struct ieee80211_ampdu_params params = { .action = action, .sta = &s->sta };

	return mt7915_ampdu_action(&s->sdata->local->hw, &s->sdata->vif, &params);
}

static void iface_up(int net)
{
	add_interface(net);
	iface[net].up = true;
	network(net);
	check("the key of a network is not taken", !group_key(net, SET_KEY));
}

static void iface_down(int net)
{
	struct sta_info *s, *next;

	for (s = iface[net].local->sta_list.first; s; s = next) {
		next = s->next;
		if (s->sdata == &iface[net])
			leave(s);
	}
	mt7915_stop_ap(&iface[net].local->hw, &iface[net].vif, NULL);
	mt7915_remove_interface(&iface[net].local->hw, &iface[net].vif);
	iface[net].up = false;
}

/* ieee80211_reconfig(): interfaces, stations, keys, and only then complete */
static void reconfig(int b)
{
	struct sta_info *s;
	int i;

	check("no restart was asked for", band[b].restart);
	band[b].restart = false;
	for (i = 0; i < IFACES; i++)
		if (iface[i].up && iface[i].local == &band[b])
			add_interface(i);
	for (i = 0; i < IFACES; i++)
		if (iface[i].up && iface[i].local == &band[b])
			network(i);
	step("a path when the interfaces are added");
	for (i = 0; i < IFACES; i++)
		if (iface[i].up && iface[i].local == &band[b])
			ieee80211_reconfig_stations(&iface[i]);
	step("a path before the keys are back");
	for (i = 0; i < IFACES; i++)
		if (iface[i].up && iface[i].local == &band[b] && !(no_encryption && i == 1))
			group_key(i, SET_KEY);
	list_for_each_entry(s, &band[b].sta_list, list)
		if (s->key)
			set_key(s, SET_KEY, s->key);
	list_for_each_entry(s, &band[b].sta_list, list) {
		check("the end of a block-ack session fails",
		      !block_ack(s, IEEE80211_AMPDU_RX_STOP));
		check("the end of a block-ack session fails",
		      !block_ack(s, IEEE80211_AMPDU_TX_STOP_CONT));
	}
	step("a path before the band is back");
	mt7915_reconfig_complete(&band[b].hw, IEEE80211_RECONFIG_TYPE_RESTART);
}

/* The chip starts again and has forgotten everything */
static bool late_complete;

int mt7915_mac_restart(struct mt7915_dev *d)
{
	/* the work of an earlier reset is only done now */
	if (late_complete)
		mt7915_reconfig_complete(&band[1].hw, IEEE80211_RECONFIG_TYPE_RESTART);
	step("a path when the reset begins");
	set_bit(MT76_RESET, &dev.mphy.state);
	set_bit(MT76_RESET, &phy5.state);
	dev.mt76.mmio.wed.running = false;
	wed_wcid_flush(0xffff);
	step("a path during the reset");
	memset(chip, 0, sizeof(chip));
	resets++;
	dev.mt76.mmio.wed.running = true;
	clear_bit(MT76_RESET, &dev.mphy.state);
	clear_bit(MT76_RESET, &phy5.state);
	step("a path when the chip runs, before its numbers are taken back");
	return 0;
}

/* ---- a router with three networks, no clients ---- */
static void router(bool wed)
{
	static const struct mt76_driver_ops drv = {
		0, mt7915_mac_sta_add, mt7915_mac_sta_event, mt7915_mac_sta_remove,
	};
	static __typeof__(*phy5.chandef.chan) channel[2] = { { 0 }, { 1 } };
	int i;

	while (num_all)
		free(all[--num_all]);
	memset(&dev, 0, sizeof(dev));
	memset(&phy5, 0, sizeof(phy5));
	memset(&phy5_7915, 0, sizeof(phy5_7915));
	memset(band, 0, sizeof(band));
	memset(iface, 0, sizeof(iface));
	memset(chip, 0, sizeof(chip));
	memset(ppe, 0, sizeof(ppe));
	memset(watched, 0, sizeof(watched));
	sooner = late_complete = key_fails = no_encryption = flush_fails = false;
	flushes = resets = 0;
	atomic64_set(&ccmp.tx_pn, 0);
	atomic64_set(&group.tx_pn, 0);

	dev.mt76.drv = &drv;
	dev.dbdc_support = true;
	dev.mt76.phys[0] = &dev.mphy;
	dev.mt76.phys[1] = &phy5;
	dev.mphy.dev = phy5.dev = &dev.mt76;
	dev.mphy.priv = &dev.phy;
	phy5.priv = &phy5_7915;
	phy5.band_idx = 1;
	dev.mphy.chandef.chan = &channel[0];
	phy5.chandef.chan = &channel[1];
	dev.phy.mt76 = &dev.mphy;
	phy5_7915.mt76 = &phy5;
	dev.phy.dev = phy5_7915.dev = &dev;
	dev.mphy.hw = dev.mt76.hw = &band[0].hw;
	phy5.hw = &band[1].hw;
	band[0].hw.priv = &dev.mphy;
	band[1].hw.priv = &phy5;
	set_bit(MT76_STATE_RUNNING, &dev.mphy.state);
	set_bit(MT76_STATE_RUNNING, &phy5.state);
	INIT_LIST_HEAD(&dev.mt76.sta_poll_list);
	INIT_LIST_HEAD(&dev.sta_rc_list);
	dev.mt76.mmio.wed = (struct mtk_wed_device){ wed, wed, 1, 1 };
	mt7915_global_wcid_init(&dev);

	for (i = 0; i < IFACES; i++) {
		iface[i].local = &band[i == 1];
		iface[i].vif.type = NL80211_IFTYPE_AP;
		iface[i].vif.addr[0] = 2;
		iface[i].vif.addr[5] = 0xa0 + i;
		iface[i].vif.cfg.ssid_len = i == 2 ? 5 : 4;
		memcpy(iface[i].vif.cfg.ssid, i == 2 ? "guest" : "home", iface[i].vif.cfg.ssid_len);
		iface_up(i);
	}
}

/* Has everybody a number of its own, and does the chip know who that is? This is
 * also what the packets need that the CPU sends.
 */
static void all_apart(void)
{
	u16 used[32 + IFACES];
	int i, k, n = 0, clients[2] = {};
	struct sta_info *s;

	for (i = 0; i < IFACES; i++) {
		if (!iface[i].up)
			continue;
		used[n] = vif_of(i)->sta.wcid.idx;
		check("the chip has lost a network that is there",
		      chip[used[n]].there &&
		      !memcmp(chip[used[n]].addr, iface[i].vif.addr, ETH_ALEN));
		check("the group key of a network is gone", chip[used[n]].group_key);
		n++;
	}
	for (k = 0; k < 2; k++)
		list_for_each_entry(s, &band[k].sta_list, list) {
			struct record *r = &chip[number(s)];

			used[n++] = number(s);
			clients[k]++;
			check("the chip has lost a client that is there",
			      r->there && !memcmp(r->addr, s->sta.addr, ETH_ALEN));
			check("the key of a client is gone", !s->key || r->key);
			check("the record of a client has a GROUP KEY", !r->group_key);
			check("mt76 has lost a client that is there",
			      dev.mt76.wcid[number(s)] == (void *)s->sta.drv_priv);
		}
	for (i = 0; i < n; i++)
		for (k = 0; k < i; k++)
			check("TWO WITH ONE NUMBER", used[i] != used[k]);
	for (i = 0; i < NUMBERS; i++) {
		if (!dev.mt76.wcid[i] || dev.mt76.wcid[i] == &dev.mt76.global_wcid)
			continue;
		for (k = 0; k < n && used[k] != i; k++)
			;
		check("a number is taken that nobody has", k < n);
	}
	check("the clients are counted wrong",
	      dev.mphy.num_sta == clients[0] && phy5.num_sta == clients[1]);
}

/* ---- mt76 itself: what a full reset leaves behind, WED or not ---- */
static void reset_cases(bool wed)
{
	struct sta_info *a, *b, *c;
	char text[7][96];
	int i;

	static const char * const what[] = {
		"a 5 GHz client leaves before its band is back",
		"a 5 GHz client loses its authorisation before its band is back",
		"the 5 GHz network is removed before its band is back",
		"an old record of a client on the other band",
		"the 5 GHz network gets a new group key before its band is back",
		"5 GHz changes beacon, network and sessions before it is back",
		"a network comes up on 5 GHz before its band is back",
	};
	for (i = 0; i < 7; i++)
		snprintf(text[i], sizeof(text[i]), "%s, full reset: %s",
			 wed ? "with WED" : "without WED", what[i]);

	router(wed);
	begin(text[0]);
	a = join(1, 1);
	join(0, 2);
	join(0, 3);
	all_apart();
	mt7915_mac_full_reset(&dev);
	reconfig(0);
	leave(a);
	join(0, 4);
	reconfig(1);
	join(1, 5);
	join(1, 6);
	all_apart();
	end();

	router(wed);
	begin(text[1]);
	a = join(1, 1);
	join(0, 2);
	join(0, 3);
	mt7915_mac_full_reset(&dev);
	reconfig(0);
	move(a, IEEE80211_STA_AUTH);
	move(a, IEEE80211_STA_AUTHORIZED);
	reconfig(1);
	all_apart();
	end();

	router(wed);
	begin(text[2]);
	join(0, 2);
	join(0, 3);
	mt7915_mac_full_reset(&dev);
	reconfig(0);
	iface_down(1);
	join(2, 4);
	join(0, 5);
	all_apart();
	end();

	router(wed);
	begin(text[3]);
	a = join(1, 1);
	b = join(0, 2);
	c = join(0, 1);
	mt7915_mac_full_reset(&dev);
	reconfig(0);
	check("the chip has lost the client that is there",
	      chip[number(b)].there && chip[number(c)].there);
	leave(a);
	reconfig(1);
	all_apart();
	end();

	router(wed);
	begin(text[4]);
	join(1, 1);
	for (i = 2; i < 6; i++)
		join(0, i);
	mt7915_mac_full_reset(&dev);
	reconfig(0);
	/* as mac80211 does it. It encrypts by itself until the key is taken */
	group_key(1, DISABLE_KEY);
	check("the key is taken without a number", group_key(1, SET_KEY) == -EOPNOTSUPP);
	reconfig(1);
	all_apart();
	end();

	router(wed);
	begin(text[5]);
	a = join(1, 1);
	for (i = 2; i < 6; i++)
		join(0, i);
	check("no block-ack session", !block_ack(a, IEEE80211_AMPDU_RX_START) &&
	      !block_ack(a, IEEE80211_AMPDU_TX_OPERATIONAL));
	mt7915_mac_full_reset(&dev);
	reconfig(0);
	i = commands;
	network(1);
	/* mt7915_update_vif_beacon(), the end of a small reset */
	mt7915_mcu_add_beacon(&band[1].hw, &iface[1].vif, 1, BSS_CHANGED_BEACON_ENABLED);
	check("a block-ack session that the chip does not know",
	      block_ack(a, IEEE80211_AMPDU_RX_START));
	check("the end of a block-ack session fails",
	      !block_ack(a, IEEE80211_AMPDU_RX_STOP) &&
	      !block_ack(a, IEEE80211_AMPDU_TX_STOP_CONT) &&
	      !block_ack(a, IEEE80211_AMPDU_TX_STOP_FLUSH));
	check("the chip hears of a network that it does not know", commands == i);
	reconfig(1);
	i = commands;
	network(1);
	check("no block-ack session when the band is back",
	      !block_ack(a, IEEE80211_AMPDU_RX_START) &&
	      !block_ack(a, IEEE80211_AMPDU_TX_OPERATIONAL));
	check("the chip does not hear of a network that is back", commands >= i + 10);
	all_apart();
	end();

	router(wed);
	begin(text[6]);
	iface_down(1);
	mt7915_mac_full_reset(&dev);
	iface_up(1);
	join(1, 1);
	reconfig(0);
	reconfig(1);
	join(0, 2);
	all_apart();
	iface_down(1);
	iface_down(2);
	all_apart();
	end();
}

#ifdef HAVE_WED_V1
static void wed_cases(void)
{
	struct sta_info *a, *b, *c;
	u16 old, next;
	int i;

	router(true);
	begin("one client leaves, another one comes");
	a = join(1, 1);
	check("no path", offer(a));
	traffic("running");
	leave(a);
	b = join(1, 2);
	check("it gets the number of the one before", number(b) != number(a));
	check("no path", offer(b));
	traffic("running");
	all_apart();
	end();

	router(true);
	begin("roaming from 2.4 to 5 GHz during a download");
	a = join(0, 1);
	check("no path", offer(a));
	b = associate(1, 1);
	b->key = &ccmp;
	set_key(b, SET_KEY, b->key);
	/* the old one stays for a while, hostapd only takes the right from it */
	move(b, IEEE80211_STA_AUTHORIZED);
	traffic("on the new band");
	check("the old band still gets a path", !offer(a));
	move(a, IEEE80211_STA_ASSOC);
	leave(a);
	check("no path on the new band", offer(b));
	traffic("on the new band");
	end();

	router(true);
	begin("a client loses its authorisation and gets it back");
	a = join(1, 1);
	check("no path", offer(a));
	move(a, IEEE80211_STA_ASSOC);
	check("its flow is still in hardware", !in_hardware(a));
	check("it gets a path", !offer(a));
	move(a, IEEE80211_STA_AUTHORIZED);
	check("no path when it is back", offer(a));
	traffic("back");
	end();

	router(true);
	begin("full reset: no path before the band is back");
	a = join(1, 1);
	b = join(0, 2);
	check("no path", offer(a) && offer(b));
	watched[0] = a;
	watched[1] = b;
	mt7915_mac_full_reset(&dev);
	reconfig(0);
	watched[1] = NULL;
	check("no path on the band that is back", offer(b));
	step("a path to 5 GHz when only 2.4 GHz is back");
	reconfig(1);
	watched[0] = NULL;
	check("no path when all is back", offer(a));
	traffic("all is back");
	all_apart();
	end();

	router(true);
	begin("full reset, open network: no path before the band is back");
	no_encryption = true;
	a = associate(1, 1);
	move(a, IEEE80211_STA_AUTHORIZED);
	((struct mt7915_vif *)iface[1].vif.drv_priv)->wed_crypto = false;
	check("no path", offer(a));
	watched[0] = a;
	mt7915_mac_full_reset(&dev);
	reconfig(1);
	watched[0] = NULL;
	check("no path when all is back", offer(a));
	end();

	router(true);
	begin("two full resets, the second before a band is back");
	a = join(1, 1);
	watched[0] = a;
	mt7915_mac_full_reset(&dev);
	reconfig(0);
	mt7915_mac_full_reset(&dev);
	reconfig(0);
	reconfig(1);
	watched[0] = NULL;
	check("no path when all is back", offer(a));
	traffic("all is back");
	end();

	router(true);
	begin("a second full reset while the work after the first one still runs");
	a = join(1, 1);
	mt7915_mac_full_reset(&dev);
	reconfig(0);
	reconfig(1);
	watched[0] = a;
	sooner = late_complete = true;
	mt7915_mac_full_reset(&dev);
	reconfig(0);
	reconfig(1);
	check("no path when all is back", in_hardware(a));
	all_apart();
	end();

	router(true);
	begin("a band that is down during a full reset gets flows later");
	iface_down(1);
	mt7915_stop(&band[1].hw, false);
	mt7915_mac_full_reset(&dev);
	reconfig(0);
	set_bit(MT76_STATE_RUNNING, &phy5.state);
	iface_up(1);
	check("no path", offer(join(1, 1)));
	mt7915_mac_full_reset(&dev);
	iface_down(1);
	mt7915_stop(&band[1].hw, false);
	reconfig(0);
	set_bit(MT76_STATE_RUNNING, &phy5.state);
	iface_up(1);
	check("no path after it went down in the reset", offer(join(1, 1)));
	traffic("up again");
	end();

	router(true);
	begin("an entry that is only known to the hardware goes with the client");
	a = join(1, 1);
	check("no path", offer(a));
	old = number(a);
	leave(a);
	uptime += MT7915_WED_V1_WCID_HOLD;
	a = join(1, 1);
	check("it does not get its old number after a minute", number(a) == old);
	/* the packet engine has brought the entry back */
	ppe[0] = (struct flow){ true, number(a), a };
	leave(a);
	end();

	router(true);
	begin("the same address in another network");
	a = join(1, 1);
	check("no path", offer(a));
	old = number(a);
	leave(a);
	b = join(2, 1);
	check("the guest network gets the number of the main one", number(b) != old);
	c = join(0, 1);
	check("2.4 GHz gets the number of 5 GHz", number(c) != old);
	leave(b);
	leave(c);
	uptime += MT7915_WED_V1_WCID_HOLD;
	a = join(1, 1);
	check("it does not get its own number again", number(a) == old);
	leave(a);
	memcpy(iface[1].vif.cfg.ssid, "shop", 4);
	a = join(1, 1);
	check("a network with a new name gets the old number", number(a) != old);
	end();

	router(true);
	begin("the same client comes back at once, and later");
	a = join(1, 1);
	check("no path", offer(a));
	old = number(a);
	leave(a);
	check("a number does not rest at all", MT7915_WED_V1_WCID_HOLD > 1);
	for (i = 0; i < MT7915_WED_V1_WCID_HOLD - 1; i++, uptime++) {
		a = associate(1, 1);
		check("it gets its old number while packets for it may wait",
		      number(a) != old);
		leave(a);
	}
	uptime++;
	a = join(1, 1);
	check("it does not get its old number after a minute", number(a) == old);
	check("no path when it is back", offer(a));
	all_apart();
	end();

	router(true);
	begin("a flush that fails: nobody gets the number until a reset");
	a = join(1, 1);
	check("no path", offer(a));
	old = number(a);
	flush_fails = true;
	leave(a);
	flush_fails = false;
	check("the entry is gone", in_hardware(a));
	/* this case is about the number alone */
	ppe[0].there = false;
	uptime += MT7915_WED_V1_WCID_HOLD;
	b = join(1, 1);
	check("the number is given out again", number(b) != old);
	leave(b);
	mt7915_mac_full_reset(&dev);
	reconfig(0);
	reconfig(1);
	uptime += MT7915_WED_V1_WCID_HOLD;
	check("the number is lost after a reset", number(join(1, 1)) == old);
	all_apart();
	end();

	router(true);
	begin("numbers after full resets");
	a = join(1, 1);
	check("no path", offer(a));
	old = number(a);
	mt7915_mac_full_reset(&dev);
	reconfig(1);
	reconfig(0);
	next = number(a);
	check("it gets its old number while packets for it may wait", next != old);
	check("no path when all is back", offer(a));
	/* a minute between two resets, so it changes between these two */
	for (i = 0; i < 10; i++) {
		uptime += MT7915_WED_V1_WCID_HOLD;
		mt7915_mac_full_reset(&dev);
		reconfig(1);
		reconfig(0);
		check("each reset uses up a number", number(a) == (i % 2 ? next : old));
		check("no path when all is back", offer(a));
	}
	all_apart();
	end();

	router(true);
	begin("no path before the chip has the key");
	a = associate(1, 1);
	move(a, IEEE80211_STA_AUTHORIZED);
	check("a path without a key", !offer(a));
	key_fails = true;
	set_key(a, SET_KEY, &ccmp);
	check("a path with a key that the chip did not take", !offer(a));
	key_fails = false;
	set_key(a, SET_KEY, &ccmp);
	check("no path with a key", offer(a));
	set_key(a, DISABLE_KEY, &ccmp);
	check("a flow outlives its key", !in_hardware(a) && !offer(a));
	set_key(a, SET_KEY, &ccmp);
	check("no path with the next key", offer(a));
	key_fails = true;
	set_key(a, SET_KEY, &ccmp);
	check("a flow goes on with an old key", !in_hardware(a) && !offer(a));
	end();

	router(true);
	begin("full reset: no path when the chip does not take the key again");
	a = join(1, 1);
	key_fails = true;
	mt7915_mac_full_reset(&dev);
	reconfig(0);
	reconfig(1);
	check("a path without a key", !offer(a));
	end();

	router(true);
	begin("a cipher that the chip cannot do");
	((struct mt7915_vif *)iface[1].vif.drv_priv)->wed_crypto = false;
	((struct mt7915_vif *)iface[1].vif.drv_priv)->mt76.cipher = 0;
	a = associate(1, 1);
	set_key(a, SET_KEY, &wep);
	move(a, IEEE80211_STA_AUTHORIZED);
	check("a path into an encrypted network in the clear", !offer(a));
	end();

	router(true);
	begin("more clients than numbers");
	for (i = 0; i < 256; i++)
		set_bit(i, dev.wed_wcid_used);
	a = join(1, 1);
	check("it gets a number of another one", number(a) > 255);
	check("a path", !offer(a));
	leave(a);
	all_apart();
	end();
}
#endif

/* ---- packet numbers ---- */

/* The chip sends this many frames with the key of this number. The client drops
 * each one that is not above the last it has seen. Returns how many it takes.
 */
static int hears(u64 *last, u16 n, int frames)
{
	int taken = 0;

	while (frames--) {
		chip[n].pn++;
		if (chip[n].pn > *last) {
			*last = chip[n].pn;
			taken++;
		}
	}
	return taken;
}

static void reset_both(void)
{
	mt7915_mac_full_reset(&dev);
	reconfig(0);
	reconfig(1);
}

static void pn_cases(bool wed)
{
	static struct ieee80211_key_conf k1, k2, igtk;
	u64 seen1 = 0, seen2 = 0, seen_group = 0, pn;
	struct sta_info *a, *b, *c;
	int i;

	router(wed);
	k1 = k2 = igtk = ccmp;
	k2.cipher = WLAN_CIPHER_SUITE_GCMP;
	igtk.cipher = WLAN_CIPHER_SUITE_AES_CMAC;
	igtk.keyidx = 4;

	begin(wed ? "a new key: no command for its packet number, with WED" :
		    "a new key: no command for its packet number");
	pn_commands = 0;
	a = associate(1, 1);
	b = associate(0, 2);
	a->key = &k1;
	b->key = &k2;
	check("the key is not taken", !set_key(a, SET_KEY, &k1) && !set_key(b, SET_KEY, &k2));
	move(a, IEEE80211_STA_AUTHORIZED);
	move(b, IEEE80211_STA_AUTHORIZED);
	check("there is one", !pn_commands);
	end();

	begin(wed ? "a full reset: both bands and the group key are still heard, with WED" :
		    "a full reset: both bands and the group key are still heard");
	hears(&seen1, number(a), 14000);
	hears(&seen2, number(b), 14000);
	hears(&seen_group, vif_of(1)->sta.wcid.idx, 500);
	for (i = 0; i < 4; i++) {
		/* the last one in the same second */
		uptime += i < 3;
		reset_both();
		check("the client on 5 GHz drops all", hears(&seen1, number(a), 50) == 50);
		check("the client on 2.4 GHz drops all", hears(&seen2, number(b), 50) == 50);
		check("the clients drop broadcasts",
		      hears(&seen_group, vif_of(1)->sta.wcid.idx, 50) == 50);
		/* more than one second brings */
		hears(&seen1, number(a), 1 << 20);
	}
	end();

	begin("the key for management frames leaves the group key alone");
	atomic64_set(&igtk.tx_pn, 7);
	pn = chip[vif_of(1)->sta.wcid.idx].pn;
	mt7915_set_key(&band[1].hw, SET_KEY, &iface[1].vif, NULL, &igtk);
	check("it does not", chip[vif_of(1)->sta.wcid.idx].pn == pn);
	end();

	begin(wed ? "no answer to the packet number: one full reset, and it is over, with WED" :
		    "no answer to the packet number: one full reset, and it is over");
	pn_lost = reset_queued = true;
	for (i = 0; reset_queued && i < 10; i++) {
		reset_queued = false;
		uptime += 5;
		reset_both();
	}
	if (i > 1)
		printf("      %d resets, and %s\n", i, reset_queued ? "the next one comes" : "no more");
	check("one leads to the next", i == 1 && !reset_queued);
	pn_lost = false;
	end();

	begin("a packet number that cannot be sent: an error, mac80211 has a safe one");
	uptime++;
	pn_fails = true;
	mt7915_mac_full_reset(&dev);
	reconfig(0);
	reconfig(1);
	check("no error", set_key(b, SET_KEY, &k2));
	check("the next frame is dropped", atomic64_read(&k2.tx_pn) >= (int64_t)seen2);
	check("a flow without a key in the chip", !wed || !offer(b));
	pn_fails = false;
	end();

	begin("an open network: no command, the client stays");
	router(wed);
	no_encryption = true;
	c = associate(1, 9);
	move(c, IEEE80211_STA_AUTHORIZED);
	mt7915_mac_full_reset(&dev);
	reconfig(0);
	pn_commands = 0;
	reconfig(1);
	check("there is one", !pn_commands);
	check("the client is gone", c->sta_state == IEEE80211_STA_AUTHORIZED);
	no_encryption = false;
	end();
}

int main(void)
{
	setvbuf(stdout, NULL, _IONBF, 0);
	reset_cases(false);
	pn_cases(false);
#ifdef HAVE_WED_V1
	reset_cases(true);
	pn_cases(true);
	wed_cases();
#else
	printf("NOTE  no support for the WED in these sources: only mt76 itself was tested\n");
#endif
	while (num_all)
		free(all[--num_all]);
	return !!failures;
}
