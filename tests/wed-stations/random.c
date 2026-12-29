// SPDX-License-Identifier: GPL-2.0-only
/*
 * Clients that come and go by chance, and two things at the same moment. See
 * run.sh. Like cases.c this has the real functions of mt76 and mac80211 (real.c)
 * with a made-up chip and packet engine, but its checks are stricter: a record in
 * the chip knows whose key it has.
 *
 *   random <seed> <lives> <steps>
 *
 * 1. "By chance": clients join, move, leave and get new keys, networks go down and
 *    up, the chip is reset and its bands come back one by one. At every lock, flag
 *    and command a flow may be offered for any client, as another CPU would do.
 *    The same seed gives the same run.
 * 2. "Two threads": one client loses its key, leaves, moves, ... while a second
 *    thread asks for a path to it and makes a flow of it. The second begins at any
 *    place of the first, stops at any of its own (with a reset only where it has
 *    said that it comes and now looks), and goes on at any later place of the
 *    first. All of these are tried, there is no chance in it. What the test does
 *    not show is a CPU that writes in another order than the program says.
 */
#include <pthread.h>
#include <semaphore.h>

/* places where another CPU may do something */
static void between(void);
/* a path is counted, and now looks whether the client may have it */
static void counted(void);
#define READ_ONCE(x) ({ between(); (x); })
#define WRITE_ONCE(x, v) do { between(); (x) = (v); between(); } while (0)
#define atomic_inc(a) do { between(); (a)->counter++; between(); } while (0)
#define mutex_lock(x) between()
#define mutex_unlock(x) between()
#define spin_lock_bh(x) between()
#define smp_mb() counted()
#define dev_err(d, f, ...) do {} while (0)
#include "stub.h"
#include "real.c"
#ifndef MT7915_WED_V1_WCID_HOLD	/* no support for the WED */
#define MT7915_WED_V1_WCID_HOLD 0
#endif

#define IFACES 4	/* 2.4 and 5 GHz, a guest network on 2.4, an open one on 5 */
#define FLOWS 16
#define CLIENTS 6	/* addresses that come and go */

static struct mt7915_dev dev;
static struct mt76_phy phy5;
static struct mt7915_phy phy5_7915;
static struct ieee80211_local band[2];
static struct ieee80211_sub_if_data iface[IFACES];
static struct ieee80211_key_conf group[IFACES];
static struct net_device netdev;
static const bool encrypted[IFACES] = { true, true, true, false };

/* what the chip knows under a number. The keys have serial numbers */
static struct record {
	bool there;
	u8 addr[ETH_ALEN], bss[ETH_ALEN];
	int key;
	bool group_key;
} chip[MT76_N_WCIDS];

static struct flow {
	bool there;
	u16 number;
	struct sta_info *to;	/* NULL when it has left */
	u8 addr[ETH_ALEN], bss[ETH_ALEN];
} ppe[FLOWS];

/* whose packets may still wait in the rings for a number, and since when no new
 * ones come
 */
static struct ring {
	bool used;
	u8 addr[ETH_ALEN], bss[ETH_ALEN], ssid[8];
	time64_t last;
} rings[256];

static bool wed_on, key_can_fail, flush_can_fail;
static int resets, serial;
static const struct mt76_wcid *adding;	/* its number may still be the old one */

/* ---- results ---- */
static const char *doing = "";
static long life, step, flows, commands;
static bool two;	/* threads */
static int begins, goes_on, stops;
static int failures, before;
static char said[12][96];
static int num_said;

static void bad(const char *what)
{
	int i;

	failures++;
	/* each kind of failure once in a part, and not all of them */
	for (i = 0; i < num_said; i++)
		if (!strcmp(said[i], what))
			return;
	if (num_said == ARRAY_SIZE(said))
		return;
	snprintf(said[num_said++], sizeof(said[0]), "%s", what);
	printf("BAD   %s. First when %s, ", what, doing);
	if (two)
		printf("path from %d to %d, stops at %d\n", begins, goes_on, stops);
	else
		printf("life %ld, step %ld\n", life, step);
	if (num_said == ARRAY_SIZE(said))
		printf("BAD   ... and more\n");
}

static void begin(void)
{
	before = failures;
	num_said = 0;
}

/* ---- chance: the same everywhere for the same seed ---- */
static u32 chance;

static u32 any(u32 n)
{
	chance ^= chance << 13;
	chance ^= chance >> 17;
	chance ^= chance << 5;
	return chance % n;
}

/* ---- names for things ---- */
static struct mt76_wcid *wcid_of(struct sta_info *s)
{
	return (struct mt76_wcid *)s->sta.drv_priv;
}

static struct mt7915_vif *vif_of(int net)
{
	return (struct mt7915_vif *)iface[net].vif.drv_priv;
}

static int net_of(struct sta_info *s) { return s->sdata - iface; }
static int band_of(int net) { return net & 1; }

/* It has its number from after the last reset */
static bool settled(const struct mt76_wcid *wcid) { return wcid->added == resets; }

/* ---- what must be true at every moment ---- */
static void check(void)
{
	struct sta_info *s;
	int i, b;

	for (i = 0; i < FLOWS; i++) {
		struct record *r = &chip[ppe[i].number];
		struct sta_info *to = ppe[i].to;

		if (!ppe[i].there)
			continue;
		rings[ppe[i].number].last = uptime;
		if (r->there && memcmp(r->addr, ppe[i].addr, ETH_ALEN))
			bad("a flow to ANOTHER CLIENT");
		else if (r->there && memcmp(r->bss, ppe[i].bss, ETH_ALEN))
			bad("a flow into ANOTHER NETWORK");
		/* When a flush fails the driver says so in the log, and nobody
		 * gets the number
		 */
		if (flush_can_fail)
			continue;
		if (!r->there)
			bad("a flow to a number without a record in the chip");
		else if (encrypted[net_of(to)] && !r->key)
			bad("a flow WITHOUT A KEY");
		else if (encrypted[net_of(to)] && (!to->key || r->key != to->key->serial))
			bad("a flow with a WRONG KEY");
	}
	/* the same for what the CPU sends */
	for (b = 0; b < 2; b++)
		list_for_each_entry(s, &band[b].sta_list, list) {
			struct record *r = &chip[wcid_of(s)->idx];

			if (!settled(wcid_of(s)) || wcid_of(s) == adding || !r->key)
				continue;
			if (r->group_key)
				bad("the record of a client has the GROUP KEY of a network");
			else if (memcmp(r->addr, s->sta.addr, ETH_ALEN))
				bad("two clients with ONE RECORD");
		}
	for (i = 0; i < IFACES; i++) {
		struct mt76_wcid *wcid = &vif_of(i)->sta.wcid;

		if (iface[i].up && wcid != adding && settled(wcid) &&
		    chip[wcid->idx].key && chip[wcid->idx].key != group[i].serial)
			bad("the record of a network has the key of ANOTHER ONE");
	}
}

static void command(const struct mt76_wcid *wcid, const char *what)
{
	char text[96];

	commands++;
	if (!settled(wcid)) {
		snprintf(text, sizeof(text), "\"%s\" goes to a number from BEFORE THE RESET", what);
		bad(text);
	}
	between();
}

/* ---- another CPU offers a flow ---- */
static void offer(struct sta_info *s)
{
#ifdef HAVE_WED_V1
	struct net_device_path_ctx ctx = { &netdev };
	struct net_device_path path = {};
	struct ring *ring;
	int i;

	if (!wed_on ||
	    mt7915_net_fill_forward_path(&s->sdata->local->hw, &s->sdata->vif, &s->sta, &ctx, &path))
		return;
	between();
	flows++;
	for (i = 0; i < FLOWS - 1 && ppe[i].there; i++)
		;
	ppe[i] = (struct flow){ true, path.mtk_wdma.wcid, s };
	memcpy(ppe[i].addr, s->sta.addr, ETH_ALEN);
	memcpy(ppe[i].bss, s->sdata->vif.addr, ETH_ALEN);

	ring = &rings[path.mtk_wdma.wcid];
	memset(ring, 0, sizeof(*ring));
	ring->used = true;
	ring->last = uptime;
	memcpy(ring->addr, s->sta.addr, ETH_ALEN);
	memcpy(ring->bss, s->sdata->vif.addr, ETH_ALEN);
	memcpy(ring->ssid, s->sdata->vif.cfg.ssid, s->sdata->vif.cfg.ssid_len);
#endif
}

/* The two threads never run at the same time: one waits while the other goes on.
 * So every run is the same.
 */
static enum { NOBODY, WAITS, STOPPED, DONE } second;
static sem_t second_goes, first_goes;
static __thread bool is_second;
static struct sta_info *target;
static int place, place_of_second, places_of_second;

static void run_second(void)
{
	sem_post(&second_goes);
	sem_wait(&first_goes);
}

static void *second_thread(void *unused)
{
	is_second = true;
	for (;;) {
		sem_wait(&second_goes);
		if (second == NOBODY)
			return NULL;
		place_of_second = 0;
		offer(target);
		if (places_of_second < place_of_second)
			places_of_second = place_of_second;
		second = DONE;
		sem_post(&first_goes);
	}
}

static void second_stops(void)
{
	second = STOPPED;
	sem_post(&first_goes);
	sem_wait(&second_goes);
}

static void finish_second(void)
{
	if (second == STOPPED)
		run_second();
}

static void between(void)
{
	static int busy;
	struct sta_info *s;
	int b;

	if (is_second && ++place_of_second == stops)
		second_stops();
	if (is_second || busy)
		return;
	busy++;
	if (two) {
		place++;
		if (second == WAITS && target && place >= begins)
			run_second();
		if (second == STOPPED && place >= goes_on)
			run_second();
	} else {
		for (b = 0; wed_on && b < 2; b++)
			list_for_each_entry(s, &band[b].sta_list, list)
				if (!any(3))
					offer(s);
	}
	check();
	busy--;
}

static void counted(void)
{
	if (is_second && !stops)
		second_stops();
	else
		between();
}

/* ---- the packet engine ---- */
int wed_wcid_flush(u16 number)
{
	int i;

	between();
	/* The path and its entry are made under the lock that a flush takes */
	finish_second();
	if (flush_can_fail && number != 0xffff && !any(6))
		return -ETIMEDOUT;
	for (i = 0; i < FLOWS; i++)
		if (number == 0xffff || ppe[i].number == number)
			ppe[i].there = false;
	between();
	return 0;
}

/* ---- the chip ---- */
int mt7915_mcu_add_sta(struct mt7915_dev *d, struct ieee80211_vif *vif,
		       struct ieee80211_sta *sta, int conn_state, bool newly)
{
	struct mt76_wcid *wcid = sta ? (struct mt76_wcid *)sta->drv_priv :
				 &((struct mt7915_vif *)vif->drv_priv)->sta.wcid;
	const u8 *addr = sta ? sta->addr : vif->addr;
	struct record *r = &chip[wcid->idx];

	command(wcid, "record");
	if (conn_state == CONN_STATE_DISCONNECT) {
		memset(r, 0, sizeof(*r));
	} else if (newly) {
		if (memcmp(r->addr, addr, ETH_ALEN) || memcmp(r->bss, vif->addr, ETH_ALEN))
			memset(r, 0, sizeof(*r));
		r->there = true;
		memcpy(r->addr, addr, ETH_ALEN);
		memcpy(r->bss, vif->addr, ETH_ALEN);
	}
	between();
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
	bool pairwise = key->flags & IEEE80211_KEY_FLAG_PAIRWISE;

	command(wcid, pairwise ? "key" : "group key");
	if (key_can_fail && !any(8))
		return -ETIMEDOUT;
	chip[wcid->idx].key = key->serial;
	chip[wcid->idx].group_key = !pairwise;
	between();
	return 0;
}

/* packet numbers are in cases.c */
struct sk_buff *mt7915_mcu_wtbl_pn_req(struct mt7915_dev *d, struct mt76_wcid *wcid,
				       int op, u64 pn)
{
	return NULL;
}

int mt76_mcu_skb_send_msg(struct mt76_dev *d, struct sk_buff *skb, int cmd, bool wait)
{
	return 0;
}

void ieee80211_iter_keys_rcu(struct ieee80211_hw *hw, struct ieee80211_vif *vif,
	void (*iter)(struct ieee80211_hw *, struct ieee80211_vif *, struct ieee80211_sta *,
		     struct ieee80211_key_conf *, void *), void *data)
{
}

int mt7915_mac_restart(struct mt7915_dev *d)
{
	between();
	set_bit(MT76_RESET, &dev.mphy.state);
	set_bit(MT76_RESET, &phy5.state);
	between();
	dev.mt76.mmio.wed.running = false;
	wed_wcid_flush(0xffff);
	between();
	memset(chip, 0, sizeof(chip));
	resets++;
	between();
	dev.mt76.mmio.wed.running = wed_on;
	between();
	clear_bit(MT76_RESET, &dev.mphy.state);
	clear_bit(MT76_RESET, &phy5.state);
	between();
	return 0;
}

/* ---- mac80211 ---- */

/* A number that a flow had goes to somebody. May packets still be on the way? The
 * driver says for a minute.
 */
static void check_number(struct sta_info *s)
{
	struct mt76_wcid *wcid = wcid_of(s);
	struct ring *ring = &rings[wcid->idx];
	u8 ssid[8] = {};

	if (!wed_on || wcid->idx > 255 || !ring->used)
		return;
	memcpy(ssid, s->sdata->vif.cfg.ssid, s->sdata->vif.cfg.ssid_len);
	if (memcmp(ring->addr, s->sta.addr, ETH_ALEN) ||
	    memcmp(ring->bss, s->sdata->vif.addr, ETH_ALEN) || memcmp(ring->ssid, ssid, 8))
		bad("the packets on the way to ANOTHER CLIENT or network go to this one");
	else if (uptime < ring->last + MT7915_WED_V1_WCID_HOLD)
		bad("the packets on the way to this client find it WITHOUT A KEY");
}

int drv_sta_state(struct ieee80211_local *local, struct ieee80211_sub_if_data *sdata,
		  struct sta_info *s, enum ieee80211_sta_state old_state,
		  enum ieee80211_sta_state new_state)
{
	int ret;

	if (old_state == IEEE80211_STA_NOTEXIST) {
		wcid_of(s)->added = resets;
		adding = wcid_of(s);
	}
	ret = mt76_sta_state(&local->hw, &sdata->vif, &s->sta, old_state, new_state);
	adding = NULL;
	if (ret)
		bad("a change of state fails");
	else if (old_state == IEEE80211_STA_NOTEXIST)
		check_number(s);
	between();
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
		if (ether_addr_equal(s->sta.addr, addr) &&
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

static void move(struct sta_info *s, enum ieee80211_sta_state to)
{
	while (s->sta_state != to) {
		int next = s->sta_state < to ? s->sta_state + 1 : s->sta_state - 1;

		drv_sta_state(s->sdata->local, s->sdata, s, s->sta_state, next);
		s->sta_state = next;
	}
}

/* ieee80211_key_enable_hw_accel() and its counterpart */
static void key_on(struct ieee80211_sub_if_data *sdata, struct sta_info *s,
		   struct ieee80211_key_conf *key)
{
	key->up = !mt7915_set_key(&sdata->local->hw, SET_KEY, &sdata->vif, s ? &s->sta : NULL, key);
	between();
}

static void key_off(struct ieee80211_sub_if_data *sdata, struct sta_info *s,
		    struct ieee80211_key_conf *key)
{
	if (!key->up)
		return;
	key->up = false;
	mt7915_set_key(&sdata->local->hw, DISABLE_KEY, &sdata->vif, s ? &s->sta : NULL, key);
	between();
}

/* ieee80211_key_replace(): a new one only goes to the chip when the old one was there */
static void new_key(struct sta_info *s)
{
	struct ieee80211_key_conf *old = s->key, *key = calloc(1, sizeof(*key));
	bool was_up = !old || old->up;

	key->cipher = WLAN_CIPHER_SUITE_CCMP;
	key->flags = IEEE80211_KEY_FLAG_PAIRWISE;
	key->serial = ++serial;
	if (old)
		key_off(s->sdata, s, old);
	s->key = key;
	if (was_up)
		key_on(s->sdata, s, key);
	free(old);
}

static void no_key(struct sta_info *s)
{
	if (!s->key)
		return;
	key_off(s->sdata, s, s->key);
	free(s->key);
	s->key = NULL;
}

static void new_group_key(int net)
{
	key_off(&iface[net], NULL, &group[net]);
	/* the chip keeps the old one until the new one comes */
	if (settled(&vif_of(net)->sta.wcid))
		chip[vif_of(net)->sta.wcid.idx].key = 0;
	group[net].serial = ++serial;
	key_on(&iface[net], NULL, &group[net]);
}

static struct sta_info *associate(int net, u8 last)
{
	struct sta_info *s = calloc(1, sizeof(*s)), **p;

	s->sdata = &iface[net];
	s->sta.addr[0] = 2;
	s->sta.addr[5] = last;
	s->sta.txq[0] = &s->txq;
	for (p = &iface[net].local->sta_list.first; *p; p = &(*p)->next)
		;
	*p = s;
	move(s, IEEE80211_STA_NONE);
	s->uploaded = true;
	move(s, IEEE80211_STA_ASSOC);
	return s;
}

static void leave(struct sta_info *s)
{
	struct ieee80211_local *local = s->sdata->local;
	struct sta_info **p;
	int i;

	for (p = &local->sta_list.first; *p != s; p = &(*p)->next)
		;
	*p = s->next;
	mt76_sta_pre_rcu_remove(&local->hw, &s->sdata->vif, &s->sta);
	between();
	if (s->sta_state == IEEE80211_STA_AUTHORIZED)
		move(s, IEEE80211_STA_ASSOC);
	no_key(s);
	move(s, IEEE80211_STA_NOTEXIST);
	finish_second();
	for (i = 0; i < FLOWS; i++)
		if (ppe[i].to == s) {
			if (ppe[i].there && !flush_can_fail) {
				bad("a flow OUTLIVES ITS CLIENT");
				ppe[i].there = false;
			}
			ppe[i].to = NULL;
		}
	for (i = 0; i < MT76_N_WCIDS; i++)
		if (dev.mt76.wcid[i] == wcid_of(s))
			bad("mt76 still points to a client that has left");
	if (target == s)
		target = NULL;
	free(s);
}

static struct ieee80211_ampdu_params session(struct sta_info *s,
					     enum ieee80211_ampdu_mlme_action action)
{
	return (struct ieee80211_ampdu_params){ .action = action, .sta = &s->sta };
}

static void block_ack(struct sta_info *s, enum ieee80211_ampdu_mlme_action action)
{
	struct ieee80211_ampdu_params params = session(s, action);
	int ret = mt7915_ampdu_action(&s->sdata->local->hw, &s->sdata->vif, &params);

	/* mac80211 warns when one of these fails */
	if (ret && action != IEEE80211_AMPDU_RX_START && action != IEEE80211_AMPDU_TX_START)
		bad("the end of a block-ack session fails");
	if (!ret && action == IEEE80211_AMPDU_RX_START && !settled(wcid_of(s)))
		bad("a block-ack session begins that the chip does not know");
}

static bool band_up(int b)
{
	int i;

	for (i = 0; i < IFACES; i++)
		if (iface[i].up && band_of(i) == b)
			return true;
	return false;
}

static void add_interface(int net)
{
	vif_of(net)->sta.wcid.added = resets;
	adding = &vif_of(net)->sta.wcid;
	if (mt7915_add_interface(&iface[net].local->hw, &iface[net].vif))
		bad("an interface cannot be added");
	adding = NULL;
	between();
}

static void changed(int net, u32 what)
{
	mt7915_bss_info_changed(&iface[net].local->hw, &iface[net].vif,
				&iface[net].vif.bss_conf, what);
}

static void start_ap(int net)
{
	iface[net].vif.bss_conf.enable_beacon = true;
	if (mt7915_start_ap(&iface[net].local->hw, &iface[net].vif, NULL))
		bad("a network cannot be started");
	changed(net, BSS_CHANGED_ALL);
}

static void iface_up(int net)
{
	int b = band_of(net);

	if (!band_up(b))
		set_bit(MT76_STATE_RUNNING, b ? &phy5.state : &dev.mphy.state);
	add_interface(net);
	iface[net].up = true;
	start_ap(net);
	if (encrypted[net]) {
		group[net].serial = ++serial;
		key_on(&iface[net], NULL, &group[net]);
	}
}

static void iface_down(int net)
{
	struct sta_info *s, *next;
	int i, b = band_of(net);

	for (s = band[b].sta_list.first; s; s = next) {
		next = s->next;
		if (s->sdata == &iface[net])
			leave(s);
	}
	if (encrypted[net])
		key_off(&iface[net], NULL, &group[net]);
	iface[net].vif.bss_conf.enable_beacon = false;
	mt7915_stop_ap(&band[b].hw, &iface[net].vif, NULL);
	changed(net, BSS_CHANGED_BEACON_ENABLED);
	mt7915_remove_interface(&band[b].hw, &iface[net].vif);
	iface[net].up = false;
	for (i = 0; i < MT76_N_WCIDS; i++)
		if (dev.mt76.wcid[i] == &vif_of(net)->sta.wcid)
			bad("mt76 still points to a network that is gone");
	if (!band_up(b))
		mt7915_stop(&band[b].hw, false);
}

/* ieee80211_reconfig(), in its order */
static void reconfig(int b)
{
	struct sta_info *s;
	int i;

	if (!band_up(b))
		goto out;
	set_bit(MT76_STATE_RUNNING, b ? &phy5.state : &dev.mphy.state);
	for (i = b; i < IFACES; i += 2)
		if (iface[i].up)
			add_interface(i);
	for (i = b; i < IFACES; i += 2)
		if (iface[i].up)
			start_ap(i);
	for (i = b; i < IFACES; i += 2)
		if (iface[i].up)
			ieee80211_reconfig_stations(&iface[i]);
	for (i = b; i < IFACES; i += 2) {
		if (!iface[i].up)
			continue;
		if (encrypted[i])
			key_on(&iface[i], NULL, &group[i]);
		list_for_each_entry(s, &band[b].sta_list, list)
			if (s->sdata == &iface[i] && s->key)
				key_on(&iface[i], s, s->key);
	}
	list_for_each_entry(s, &band[b].sta_list, list) {
		block_ack(s, IEEE80211_AMPDU_RX_STOP);
		block_ack(s, IEEE80211_AMPDU_TX_STOP_CONT);
	}
	mt7915_reconfig_complete(&band[b].hw, IEEE80211_RECONFIG_TYPE_RESTART);
out:
	band[b].restart = false;
	between();
}

static void nobody(void)
{
	struct sta_info *s, *next;
	int b;

	target = NULL;
	for (b = 0; b < 2; b++) {
		for (s = band[b].sta_list.first; s; s = next) {
			next = s->next;
			free(s->key);
			free(s);
		}
		band[b].sta_list.first = NULL;
	}
}

static void router(void)
{
	static const struct mt76_driver_ops drv = {
		0, mt7915_mac_sta_add, mt7915_mac_sta_event, mt7915_mac_sta_remove,
	};
	static __typeof__(*phy5.chandef.chan) channel[2] = { { 0 }, { 1 } };
	int i;

	nobody();
	memset(&dev, 0, sizeof(dev));
	memset(&phy5, 0, sizeof(phy5));
	memset(&phy5_7915, 0, sizeof(phy5_7915));
	memset(band, 0, sizeof(band));
	memset(iface, 0, sizeof(iface));
	memset(group, 0, sizeof(group));
	memset(chip, 0, sizeof(chip));
	memset(ppe, 0, sizeof(ppe));
	memset(rings, 0, sizeof(rings));
	resets = 0;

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
	INIT_LIST_HEAD(&dev.mt76.sta_poll_list);
	INIT_LIST_HEAD(&dev.sta_rc_list);
	dev.mt76.mmio.wed = (struct mtk_wed_device){ wed_on, wed_on, 1, 1 };
	mt7915_global_wcid_init(&dev);

	for (i = 0; i < IFACES; i++) {
		iface[i].local = &band[band_of(i)];
		iface[i].vif.type = NL80211_IFTYPE_AP;
		iface[i].vif.addr[0] = 2;
		iface[i].vif.addr[5] = 0xa0 + i;
		iface[i].vif.cfg.ssid_len = 5;
		memcpy(iface[i].vif.cfg.ssid, i < 2 ? "home0" : "gues0", 5);
		group[i].cipher = WLAN_CIPHER_SUITE_CCMP;
		group[i].keyidx = 1;
		iface_up(i);
	}
}

/* ---- 1. by chance ---- */
static struct sta_info *anybody(void)
{
	struct sta_info *s, *all[IFACES * CLIENTS];
	int n = 0, b;

	for (b = 0; b < 2; b++)
		list_for_each_entry(s, &band[b].sta_list, list)
			all[n++] = s;
	return n ? all[any(n)] : NULL;
}

static void something(void)
{
	struct sta_info *s = anybody(), *old;
	int net = any(IFACES), last = any(CLIENTS), what = any(120);

	uptime += any(15);
	if (what < 28) {
		doing = "a client joins or moves";
		if (!iface[net].up)
			return;
		list_for_each_entry(old, &iface[net].local->sta_list, list)
			if (old->sdata == &iface[net] && old->sta.addr[5] == last) {
				leave(old);
				break;
			}
		s = associate(net, last);
		if (!any(8))
			return;
		if (encrypted[net])
			new_key(s);
		if (any(8))
			move(s, IEEE80211_STA_AUTHORIZED);
	} else if (what < 44) {
		doing = "a client leaves";
		if (s)
			leave(s);
	} else if (what < 52) {
		doing = "a client loses its authorisation";
		if (s && s->sta_state == IEEE80211_STA_AUTHORIZED)
			move(s, IEEE80211_STA_ASSOC);
	} else if (what < 58) {
		doing = "a client is authorised again";
		/* not when it has come up on another network, hostapd has dropped it */
		if (s && s->sta_state == IEEE80211_STA_ASSOC &&
		    (wcid_of(s)->sta || !settled(wcid_of(s))) &&
		    (s->key || !encrypted[net_of(s)]))
			move(s, IEEE80211_STA_AUTHORIZED);
	} else if (what < 68) {
		doing = "a client gets a new key";
		if (s && s->key)
			new_key(s);
	} else if (what < 71) {
		doing = "a client loses its key";
		if (s && s->sta_state == IEEE80211_STA_AUTHORIZED) {
			no_key(s);
			move(s, IEEE80211_STA_ASSOC);
		}
	} else if (what < 77) {
		doing = "a network gets a new group key";
		if (iface[net].up && encrypted[net])
			new_group_key(net);
	} else if (what < 81) {
		doing = "a network goes down";
		if (iface[net].up)
			iface_down(net);
	} else if (what < 89) {
		doing = "a network comes up";
		if (iface[net].up)
			return;
		if (!any(3))
			iface[net].vif.cfg.ssid[4] = '0' + any(3);
		iface_up(net);
	} else if (what < 92) {
		doing = "the chip is reset";
		mt7915_mac_full_reset(&dev);
	} else if (what < 101) {
		doing = "a band comes back after a reset";
		if (band[net & 1].restart)
			reconfig(net & 1);
	} else if (what < 106) {
		doing = "a beacon or a network changes";
		if (iface[net].up)
			changed(net, 1 << (1 + any(11)));
	} else if (what < 108) {
		doing = "a network starts again";
		if (iface[net].up)
			start_ap(net);
	} else if (what < 109) {
		/* mt7915_update_vif_beacon(), the end of a small reset */
		doing = "the beacons go to the chip again";
		if (iface[net].up)
			mt7915_mcu_add_beacon(&iface[net].local->hw, &iface[net].vif, 1,
					      BSS_CHANGED_BEACON_ENABLED);
	} else if (what < 111) {
		doing = "a band changes its channel";
		ieee80211_iterate_active_interfaces(&band[net & 1].hw, 0,
						    mt7915_bss_rfch_update_iter,
						    band_of(net) ? &phy5_7915 : &dev.phy);
	} else if (what < 117) {
		doing = "a block-ack session begins or ends";
		if (s)
			block_ack(s, any(7));
	} else if (s) {
		u32 rates = IEEE80211_RC_SUPP_RATES_CHANGED | IEEE80211_RC_SMPS_CHANGED;

		doing = "a client gets other limits";
		mt7915_sta_set_airtime_weight(&s->sdata->local->hw, &s->sdata->vif, &s->sta, 256);
		mt7915_sta_set_txpwr(&s->sdata->local->hw, &s->sdata->vif, &s->sta);
		/* mt7915_set_bitrate_mask() */
		mt7915_sta_rc_work(&rates, &s->sta);
		mt7915_mac_sta_rc_work(&dev.rc_work);
	}
	doing = "nothing happens";
	between();
}

static void by_chance(u32 seed, long lives, long steps, bool wed, bool keys, bool flushes)
{
	long total_resets = 0;

	begin();
	wed_on = wed;
	key_can_fail = keys;
	flush_can_fail = flushes;
	flows = commands = 0;
	for (life = 1; life <= lives; life++) {
		chance = (seed + life * 0x9e3779b1u) | 1;
		router();
		for (step = 0; step < steps; step++)
			something();
		total_resets += resets;
	}
	nobody();
	wed_on = key_can_fail = flush_can_fail = false;
	if (!commands || !total_resets || (wed && !flows))
		bad("the test has not tested anything");
	if (failures == before)
		printf("ok    by chance, %s%s%s: %ld times %ld steps, %ld resets, %ld flows\n",
		       wed ? "with WED" : "without WED",
		       keys ? ", the chip refuses keys" : "",
		       flushes ? ", flushes fail" : "", lives, steps, total_resets, flows);
}

/* ---- 2. two threads ---- */
#ifdef HAVE_WED_V1
static void op_new_key(void) { new_key(target); }
static void op_leave(void) { leave(target); }

static void op_right_lost(void)
{
	move(target, IEEE80211_STA_ASSOC);
	move(target, IEEE80211_STA_AUTHORIZED);
}

static void op_key_lost(void)
{
	no_key(target);
	move(target, IEEE80211_STA_ASSOC);
	new_key(target);
	move(target, IEEE80211_STA_AUTHORIZED);
}

static void op_move(void)
{
	struct sta_info *s = associate(0, target->sta.addr[5]);

	new_key(s);
	move(s, IEEE80211_STA_AUTHORIZED);
	leave(target);
}

static void op_reset(void)
{
	mt7915_mac_full_reset(&dev);
	reconfig(0);
	reconfig(1);
}

static void op_reset_and_leave(void)
{
	mt7915_mac_full_reset(&dev);
	reconfig(0);
	leave(target);
	reconfig(1);
}

static const struct {
	const char *what;
	void (*op)(void);
} ops[] = {
	{ "a client gets a new key", op_new_key },
	{ "a client leaves", op_leave },
	{ "a client loses its authorisation and gets it back", op_right_lost },
	{ "a client loses its key and gets another one", op_key_lost },
	{ "a client moves to the other band", op_move },
	{ "the chip is reset", op_reset },
	{ "a client leaves during a reset", op_reset_and_leave },
};

/* One run. Returns how many places there are */
static int one_run(void (*op)(void), int at, int stop, int then)
{
	struct sta_info *s;
	int places;

	second = NOBODY;
	router();
	s = associate(1, 1);
	new_key(s);
	move(s, IEEE80211_STA_AUTHORIZED);
	offer(s);

	begins = at;
	stops = stop;
	goes_on = then;
	place = 0;
	second = at ? WAITS : NOBODY;
	target = s;
	op();
	places = place;
	finish_second();
	if (target) {
		/* It leaves later. Nobody comes in between now */
		check();
		second = NOBODY;
		leave(target);
	}
	return places;
}

static void two_threads(void)
{
	pthread_t thread;
	int i, a, b, c, n;

	two = wed_on = true;
	sem_init(&second_goes, 0, 0);
	sem_init(&first_goes, 0, 0);
	pthread_create(&thread, NULL, second_thread, NULL);
	for (i = 0; i < ARRAY_SIZE(ops); i++) {
		int runs = 0;

		begin();
		doing = ops[i].what;
		flows = 0;
		n = one_run(ops[i].op, 0, 0, 0);
		/* 0 is where it has said that it comes. Too many places for all of
		 * them with a reset
		 */
		for (c = 0; c <= (n > 100 ? 0 : places_of_second); c++)
			for (a = 1; a <= n; a++)
				for (b = a; b <= n + 1; b++, runs++)
					one_run(ops[i].op, a, c, b);
		if (n < 10 || places_of_second < 5 || flows <= runs)
			bad("the test has not tested anything");
		if (failures == before)
			printf("ok    two threads, %s: %d runs, %ld paths\n",
			       ops[i].what, runs, flows - runs - 1);
	}
	second = NOBODY;
	sem_post(&second_goes);
	pthread_join(thread, NULL);
	nobody();
	two = wed_on = false;
}
#endif

int main(int argc, char **argv)
{
	u32 seed;
	long lives, steps;

	if (argc != 4)
		return 2;
	setvbuf(stdout, NULL, _IONBF, 0);
	seed = atol(argv[1]);
	lives = atol(argv[2]);
	steps = atol(argv[3]);

	by_chance(seed, lives, steps, false, false, false);
	by_chance(seed, lives, steps, false, true, false);
#ifdef HAVE_WED_V1
	by_chance(seed, lives, steps, true, false, false);
	by_chance(seed, lives, steps, true, true, false);
	by_chance(seed, lives, steps, true, false, true);
	two_threads();
#endif
	return !!failures;
}
