// SPDX-License-Identifier: GPL-2.0-only
/*
 * Runs the hardware NAT code of the airoha_eth driver on a PC, under the
 * kernel's own flow table and with a PPE that is only a few arrays. It shows
 * that the driver does what we mean it to do, not that the chip likes it.
 */
/* The driver itself is not in this kernel, only its header files are asked for */
#define CONFIG_NET_AIROHA 1
#define CONFIG_NET_AIROHA_NPU 1

#include <kunit/device.h>
#include <kunit/test-bug.h>
#include <kunit/test.h>
#include <linux/dma-mapping.h>
#include <linux/soc/airoha/airoha_offload.h>
#include <net/dsa.h>
#include <net/netfilter/nf_conntrack.h>
#include <net/netfilter/nf_conntrack_acct.h>
#include <net/netfilter/nf_conntrack_zones.h>
#include <net/netfilter/nf_flow_table.h>

/* No DMA and no NPU on the PC */
#undef dmam_alloc_coherent
#define dmam_alloc_coherent(dev, size, dma, gfp) \
	(*(dma) = 0x80000000, fake_no_memory ? NULL : devm_kzalloc(dev, size, gfp))
#define airoha_npu_get(dev)	((struct airoha_npu *)ERR_PTR(-ENODEV))
/* One socket of the switch behind the Ethernet port, as on the router */
#define dsa_port_from_netdev(dev) \
	((dev) == fake_lan ? &fake_lan_port : (struct dsa_port *)ERR_PTR(-ENODEV))

static bool fake_no_memory;
static struct net_device *fake_lan;
static struct dsa_port fake_cpu_port;
static struct dsa_port fake_lan_port = { .index = 3, .cpu_dp = &fake_cpu_port };

#include "airoha_ppe.c"
#include "airoha_ppe_debugfs.c"
/* some functions of airoha_eth.c, see run.sh */
#define airoha_dev_tc_matchall(dev, f)	(-EOPNOTSUPP)
#include "airoha_eth_test.h"
#ifndef HAVE_WIFI
static bool airoha_ppe_wifi_wanted;
#endif

#define SRAM_ENTRIES	256
#define DRAM_ENTRIES	16384
#define ENTRY_WORDS	(PPE_ENTRY_SIZE / 4)

/* The PPE */
static u32 fake_reg[0x4000 / 4];
static u32 fake_sram[SRAM_ENTRIES][ENTRY_WORDS];
static bool fake_sram_stuck;
static int fake_dead_reads;
static struct net_device *fake_gdm;

/* A packet that the PPE has been busy with: it brings (part of) an entry back.
 * It does so when the driver asks whether the PPE is busy, so many times.
 */
static int fake_late;
static u32 *fake_late_entry, fake_late_words[ENTRY_WORDS], fake_late_size;
/* What else happens at that moment, once */
static void (*fake_meanwhile)(void);

u32 airoha_rr(void __iomem *base, u32 offset)
{
	/* Stock's code reads counters for groups of flows here. The router has
	 * only group 0, this is its answer for the others.
	 */
	if (offset >= 0x2010) {
		fake_dead_reads++;
		return 0xdeadbeef;
	}

	if (offset == REG_PPE_GLO_CFG(0) && fake_late) {
		fake_late--;
		memcpy(fake_late_entry, fake_late_words, fake_late_size);
	}
	if (offset == REG_PPE_GLO_CFG(0) && fake_meanwhile) {
		void (*meanwhile)(void) = fake_meanwhile;

		fake_meanwhile = NULL;
		meanwhile();
	}

	return fake_reg[offset / 4];
}

void airoha_wr(void __iomem *base, u32 offset, u32 val)
{
	u32 *window = &fake_reg[REG_PPE_RAM_ENTRY(0, 0) / 4];

	if (offset == REG_PPE_RAM_CTRL(0) && !fake_sram_stuck) {
		u32 idx = FIELD_GET(PPE_SRAM_CTRL_ENTRY_MASK, val);

		if (val & PPE_SRAM_CTRL_WR_MASK)
			memcpy(fake_sram[idx], window, PPE_ENTRY_SIZE);
		else
			memcpy(window, fake_sram[idx], PPE_ENTRY_SIZE);
		val |= PPE_SRAM_CTRL_ACK_MASK;
	}

	fake_reg[offset / 4] = val;
}

u32 airoha_rmw(void __iomem *base, u32 offset, u32 mask, u32 val)
{
	val |= airoha_rr(base, offset) & ~mask;
	airoha_wr(base, offset, val);

	return val;
}

int airoha_get_fe_port(struct airoha_gdm_dev *dev)
{
	return dev->port->id;
}

bool airoha_is_valid_gdm_dev(struct airoha_eth *eth, struct airoha_gdm_dev *dev)
{
	return dev == netdev_priv(fake_gdm);
}

void airoha_npu_put(struct airoha_npu *npu)
{
}

/* The test */
struct ppe_test {
	struct airoha_eth eth;
	struct airoha_eth_soc_data soc;
	struct airoha_gdm_port port;
	struct net_device *wifi;
	struct nf_flowtable table;
	struct flow_block_cb *block_cb;
};

static const u8 mac_router[] = { 0x02, 0x11, 0x22, 0x33, 0x44, 0x55 };
static const u8 mac_isp[] = { 0x02, 0x66, 0x77, 0x88, 0x99, 0xaa };
static const u8 mac_pc[] = { 0x02, 0xbb, 0xcc, 0xdd, 0xee, 0xff };

#define IP_PC		0xc0a8010a
#define IP_WAN		0xcb007102
#define IP_SERVER	0xc6336407

/* As in the driver, and as the switch hands it on for its sockets */
static int fake_setup_tc(struct net_device *dev, enum tc_setup_type type, void *data)
{
	if (type != TC_SETUP_BLOCK && type != TC_SETUP_FT)
		return -EOPNOTSUPP;

	return airoha_dev_setup_tc_block(fake_gdm, data);
}

static const struct net_device_ops wired_ops = {
	.ndo_setup_tc = fake_setup_tc,
};

#ifdef HAVE_WIFI
/* WiFi: the stations and what the driver of the WiFi chip says about them */
static struct fake_station {
	u8 mac[ETH_ALEN];
	bool there;
	struct airoha_wdma_info info;
} fake_stations[4];
static int fake_lookups;
static bool switches_off;

static int fake_wifi_path(struct net_device_path_ctx *ctx, struct net_device_path *path)
{
	int i;

	fake_lookups++;
	for (i = 0; i < ARRAY_SIZE(fake_stations); i++) {
		struct fake_station *sta = &fake_stations[i];

		if (!sta->there || !ether_addr_equal(ctx->daddr, sta->mac))
			continue;

		path->type = DEV_PATH_MTK_WDMA;
		path->dev = ctx->dev;
		path->mtk_wdma.wdma_idx = sta->info.idx;
		path->mtk_wdma.queue = sta->info.queue;
		path->mtk_wdma.wcid = sta->info.wcid;
		path->mtk_wdma.bss = sta->info.bss;
		ctx->dev = NULL;
		return 0;
	}

	return -ENOENT;
}

static const struct net_device_ops wifi_ops = {
	.ndo_fill_forward_path = fake_wifi_path,
};
#else
static bool switches_off;
static const struct net_device_ops wifi_ops = {};
#endif

static int ppe_test_suite_init(struct kunit_suite *suite)
{
	switches_off = !airoha_ppe_wanted && !airoha_ppe_wifi_wanted;

	return 0;
}

static int ppe_test_action(struct net *net, struct flow_offload *flow,
			   enum flow_offload_tuple_dir dir,
			   struct nf_flow_rule *rule)
{
	if (flow->tuplehash[dir].tuple.l3proto == AF_INET6)
		return nf_flow_rule_route_ipv6(net, flow, dir, rule);

	return nf_flow_rule_route_ipv4(net, flow, dir, rule);
}

static const struct nf_flowtable_type ppe_test_table = {
	.action = ppe_test_action,
};

static int ppe_test_block_cb(enum tc_setup_type type, void *data, void *priv)
{
	return airoha_ppe_setup_tc_block_cb(priv, data);
}

static struct net_device *ppe_test_netdev(struct kunit *test, const char *name)
{
	struct net_device *dev;

	dev = alloc_netdev(sizeof(struct airoha_gdm_dev), name, NET_NAME_UNKNOWN,
			   ether_setup);
	KUNIT_ASSERT_NOT_NULL(test, dev);
	dev->netdev_ops = &wired_ops;
	dev->features |= NETIF_F_HW_TC;
	eth_hw_addr_set(dev, mac_router);
	KUNIT_ASSERT_EQ(test, register_netdev(dev), 0);

	return dev;
}

static int ppe_test_init(struct kunit *test)
{
	struct airoha_gdm_dev *gdm;
	struct ppe_test *t;

	t = kunit_kzalloc(test, sizeof(*t), GFP_KERNEL);
	KUNIT_ASSERT_NOT_NULL(test, t);
	test->priv = t;

	memset(fake_reg, 0, sizeof(fake_reg));
	memset(fake_sram, 0xff, sizeof(fake_sram));
	fake_sram_stuck = false;
	fake_no_memory = false;
	fake_dead_reads = 0;
	fake_late = 0;
	fake_meanwhile = NULL;
#ifdef HAVE_WIFI
	fake_lookups = 0;
	memset(fake_stations, 0, sizeof(fake_stations));
#endif
	/* what the hardware has in the bits that nobody writes */
	fake_reg[REG_PPE_TB_CFG(0) / 4] = 0x07000000;
	fake_reg[REG_PPE_GLO_CFG(0) / 4] = 0x0000003c;
	airoha_ppe_wanted = true;
	airoha_ppe_pppoe_udp = true; /* all flows here are UDP */
	init_net.ct.sysctl_acct = 1;

	fake_gdm = ppe_test_netdev(test, "gdm%d");
	fake_lan = ppe_test_netdev(test, "lan%d");
	fake_cpu_port.conduit = fake_gdm;
	t->wifi = ppe_test_netdev(test, "wifi%d");
	t->wifi->netdev_ops = &wifi_ops;

	t->soc.version = en7523;
	t->soc.num_ppe = 1;
	t->soc.ppe_sram_entries = SRAM_ENTRIES;
	t->soc.ppe_dram_entries = DRAM_ENTRIES;
	t->eth.soc = &t->soc;
	t->eth.dev = kunit_device_register(test, "ppe");
	KUNIT_ASSERT_NOT_ERR_OR_NULL(test, t->eth.dev);
	t->eth.ports[0] = &t->port;
	t->port.id = 1;
	gdm = netdev_priv(fake_gdm);
	gdm->eth = &t->eth;
	gdm->port = &t->port;
	rcu_assign_pointer(gdm->qdma, &t->eth.qdma[0]);
	t->port.devs[0] = gdm;
	set_bit(__LINK_STATE_START, &fake_gdm->state);
	set_bit(DEV_STATE_REGISTERED, &t->eth.state);
	KUNIT_ASSERT_EQ(test, airoha_ppe_init(&t->eth), 0);

	t->table.type = &ppe_test_table;
	t->table.flags = NF_FLOWTABLE_HW_OFFLOAD | NF_FLOWTABLE_COUNTER;
	write_pnet(&t->table.net, &init_net);
	KUNIT_ASSERT_EQ(test, nf_flow_table_init(&t->table), 0);
	/* the test looks after the flows itself */
	cancel_delayed_work_sync(&t->table.gc_work);
	t->block_cb = flow_block_cb_alloc(ppe_test_block_cb, t, &t->eth.ppe->dev, NULL);
	KUNIT_ASSERT_NOT_ERR_OR_NULL(test, t->block_cb);
	list_add(&t->block_cb->list, &t->table.flow_block.cb_list);

	return 0;
}

static void ppe_test_exit(struct kunit *test)
{
	struct ppe_test *t = test->priv;

	nf_flow_table_free(&t->table);
	flow_block_cb_free(t->block_cb);

	/* Nothing may be left when all flows are gone */
	KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 0);
	KUNIT_EXPECT_TRUE(test, hlist_empty(&t->eth.ppe->pending_flows));
	KUNIT_EXPECT_EQ(test, fake_dead_reads, 0);
	airoha_ppe_wifi_wanted = false;
#ifdef HAVE_WIFI
	KUNIT_EXPECT_TRUE(test, hlist_empty(&t->eth.ppe->wdma_flows));
#endif

	airoha_ppe_deinit(&t->eth);
#ifdef HAVE_WIFI
	KUNIT_EXPECT_EQ(test, airoha_ppe_wdma_flush(0, 0), 0);
#endif
	KUNIT_EXPECT_FALSE(test, airoha_ppe_is_enabled(&t->eth, 0));

	clear_bit(__LINK_STATE_START, &fake_gdm->state);
	unregister_netdev(fake_gdm);
	free_netdev(fake_gdm);
	unregister_netdev(fake_lan);
	free_netdev(fake_lan);
	unregister_netdev(t->wifi);
	free_netdev(t->wifi);
}

static void ppe_test_to(struct flow_offload_tuple *tuple, struct net_device *dev,
			const u8 *mac)
{
	tuple->iifidx = fake_gdm->ifindex;
	tuple->xmit_type = FLOW_OFFLOAD_XMIT_DIRECT;
	tuple->mtu = 1500;
	tuple->out.ifidx = dev->ifindex;
	tuple->out.hw_ifidx = dev->ifindex;
	ether_addr_copy(tuple->out.h_source, mac_router);
	ether_addr_copy(tuple->out.h_dest, mac);
}

/* A UDP flow from the PC, as after the first packets both ways */
static struct flow_offload *ppe_test_flow(struct kunit *test, u8 family, u16 port)
{
	struct nf_conntrack_tuple orig = {}, repl = {};
	struct flow_offload *flow;
	struct nf_conn *ct;

	orig.src.l3num = family;
	orig.dst.protonum = IPPROTO_UDP;
	orig.src.u.udp.port = htons(port);
	orig.dst.u.udp.port = htons(443);
	repl = orig;
	repl.src.u.udp.port = htons(443);
	repl.dst.u.udp.port = htons(port);

	if (family == AF_INET) {
		orig.src.u3.ip = htonl(IP_PC);
		orig.dst.u3.ip = htonl(IP_SERVER);
		repl.src.u3.ip = htonl(IP_SERVER);
		repl.dst.u3.ip = htonl(IP_WAN);
		repl.dst.u.udp.port = htons(port + 1000);
	} else {
		ipv6_addr_set(&orig.src.u3.in6, htonl(0x20010db8), htonl(1), 0, htonl(0x10));
		ipv6_addr_set(&orig.dst.u3.in6, htonl(0x20010db8), htonl(2), 0, htonl(0x20));
		repl.src.u3 = orig.dst.u3;
		repl.dst.u3 = orig.src.u3;
	}

	ct = nf_conntrack_alloc(&init_net, &nf_ct_zone_dflt, &orig, &repl, GFP_KERNEL);
	KUNIT_ASSERT_NOT_ERR_OR_NULL(test, ct);
	refcount_set(&ct->ct_general.use, 1);
	KUNIT_ASSERT_NOT_NULL(test, nf_ct_acct_ext_add(ct, GFP_KERNEL));
	ct->status |= IPS_CONFIRMED;
	if (family == AF_INET)
		ct->status |= IPS_SRC_NAT;

	flow = flow_offload_alloc(ct);
	KUNIT_ASSERT_NOT_NULL(test, flow);
	flow->type = NF_FLOW_OFFLOAD_ROUTE;
	__set_bit(NF_FLOW_HW_BIDIRECTIONAL, &flow->flags);
	nf_ct_put(ct);

	ppe_test_to(&flow->tuplehash[0].tuple, fake_gdm, mac_isp);
	ppe_test_to(&flow->tuplehash[1].tuple, fake_gdm, mac_pc);

	return flow;
}

static void ppe_test_add(struct kunit *test, struct flow_offload *flow)
{
	struct ppe_test *t = test->priv;

	KUNIT_ASSERT_EQ(test, flow_offload_add(&t->table, flow), 0);
	nf_flow_table_offload_flush(&t->table);
}

/* What the flow table does every few seconds */
static void ppe_test_poll(struct ppe_test *t, struct flow_offload *flow)
{
	flow->timeout = nf_flowtable_time_stamp + 10 * HZ;
	nf_flow_table_gc_run(&t->table);
	nf_flow_table_offload_flush(&t->table);
}

static u32 *ppe_test_entry(struct ppe_test *t, u32 hw_idx)
{
	if (hw_idx < SRAM_ENTRIES)
		return fake_sram[hw_idx];

	return t->eth.ppe->foe + (SRAM_ENTRIES + hw_idx - DRAM_ENTRIES) * PPE_ENTRY_SIZE;
}

static u32 ppe_test_state(struct ppe_test *t, u32 hw_idx)
{
	return FIELD_GET(AIROHA_FOE_IB1_BIND_STATE, ppe_test_entry(t, hw_idx)[0]);
}

static void ppe_test_set_state(struct ppe_test *t, u32 hw_idx, u32 state)
{
	u32 *entry = ppe_test_entry(t, hw_idx);

	memset(entry, 0, PPE_ENTRY_SIZE);
	entry[0] = FIELD_PREP(AIROHA_FOE_IB1_BIND_STATE, state);
}

static struct sk_buff *ppe_test_skb(struct kunit *test, struct flow_offload *flow, int dir)
{
	struct flow_offload_tuple *tuple = &flow->tuplehash[dir].tuple;
	struct sk_buff *skb;
	struct udphdr *uh;

	skb = alloc_skb(256, GFP_KERNEL);
	KUNIT_ASSERT_NOT_NULL(test, skb);
	skb_reset_mac_header(skb);
	skb_put_zero(skb, ETH_HLEN);
	eth_hdr(skb)->h_proto = htons(tuple->l3proto == AF_INET ? ETH_P_IP : ETH_P_IPV6);
	skb_pull(skb, ETH_HLEN);
	skb_reset_network_header(skb);

	if (tuple->l3proto == AF_INET) {
		struct iphdr *iph = skb_put_zero(skb, sizeof(*iph));

		iph->version = 4;
		iph->ihl = 5;
		iph->protocol = IPPROTO_UDP;
		iph->tot_len = htons(sizeof(*iph) + sizeof(*uh));
		iph->saddr = tuple->src_v4.s_addr;
		iph->daddr = tuple->dst_v4.s_addr;
	} else {
		struct ipv6hdr *ip6h = skb_put_zero(skb, sizeof(*ip6h));

		ip6h->version = 6;
		ip6h->nexthdr = IPPROTO_UDP;
		ip6h->payload_len = htons(sizeof(*uh));
		ip6h->saddr = tuple->src_v6;
		ip6h->daddr = tuple->dst_v6;
	}

	uh = skb_put_zero(skb, sizeof(*uh));
	uh->source = tuple->src_port;
	uh->dest = tuple->dst_port;

	return skb;
}

/* A packet of the flow reaches the CPU, and the PPE names this entry for it */
static void ppe_test_rx(struct kunit *test, struct flow_offload *flow, int dir, u32 hw_idx)
{
	struct sk_buff *skb = ppe_test_skb(test, flow, dir);
	struct ppe_test *t = test->priv;
	u32 sw_idx;

	/* one packet in 100 ms is looked at */
	if (!airoha_ppe_hw_to_sw_idx(t->eth.ppe, hw_idx, &sw_idx))
		t->eth.ppe->foe_check_time[sw_idx] = (u16)jiffies - HZ;
	airoha_ppe_check_skb(&t->eth.ppe->dev, skb, hw_idx, false);
	kfree_skb(skb);
}

/* The PPE forwards packets without the CPU */
static void ppe_test_forward(struct ppe_test *t, u32 hw_idx)
{
	fake_reg[0x2000 / 4] += 118;
	fake_reg[0x2008 / 4]++;
	FIELD_MODIFY(AIROHA_FOE_IB1_BIND_TIMESTAMP, ppe_test_entry(t, hw_idx),
		     fake_reg[REG_FE_FOE_TS / 4]);
}

static void ppe_test_off_by_default(struct kunit *test)
{
	struct ppe_test *t = test->priv;
	struct flow_offload *flow = ppe_test_flow(test, AF_INET, 5000);

	KUNIT_EXPECT_TRUE(test, switches_off);
	airoha_ppe_wanted = false;
	ppe_test_add(test, flow);

	KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 0);
	KUNIT_EXPECT_EQ(test, fake_reg[REG_PPE_GLO_CFG(0) / 4], 0x3c);
	KUNIT_EXPECT_EQ(test, fake_reg[REG_PPE_TB_CFG(0) / 4], 0x07000000);
	KUNIT_EXPECT_EQ(test, fake_reg[REG_PPE_PPE_FLOW_CFG(0) / 4], 0);
	KUNIT_EXPECT_NULL(test, t->eth.ppe->foe);

	/* whatever the PPE says about a packet, nothing comes of it */
	ppe_test_rx(test, flow, 0, 5);
	ppe_test_rx(test, flow, 0, DRAM_ENTRIES + 7);
	KUNIT_EXPECT_EQ(test, fake_reg[REG_PPE_RAM_CTRL(0) / 4], 0);
}

static void ppe_test_keepalive_copies(struct kunit *test)
{
	struct ppe_test *t = test->priv;
	u32 reason;

	for (reason = 0; reason < 32; reason++)
		KUNIT_EXPECT_FALSE(test, airoha_qdma_is_keepalive_copy(&t->eth, reason));

	ppe_test_add(test, ppe_test_flow(test, AF_INET, 5000));
	for (reason = 0; reason < 32; reason++)
		KUNIT_EXPECT_EQ(test, airoha_qdma_is_keepalive_copy(&t->eth, reason),
				reason == 0x15);

	t->soc.version = en7581;
	KUNIT_EXPECT_FALSE(test, airoha_qdma_is_keepalive_copy(&t->eth, 0x15));
	t->soc.version = en7523;
}

static void ppe_test_mac_range(struct kunit *test)
{
	struct airoha_gdm_dev *gdm = netdev_priv(fake_gdm);
	static const u8 mac_last[] = { 0x02, 0x11, 0x22, 0xff, 0xff, 0xff };
	struct ppe_test *t = test->priv;

	/* the switch ports have the next address */
	KUNIT_EXPECT_EQ(test, airoha_set_macaddr(gdm, mac_router), 0);
	KUNIT_EXPECT_EQ(test, fake_reg[0x40 / 4], 0x021122);
	KUNIT_EXPECT_EQ(test, fake_reg[0x44 / 4], 0x334455);
	KUNIT_EXPECT_EQ(test, fake_reg[0x48 / 4], 0x334456);

	/* there is no next one within the range */
	KUNIT_EXPECT_EQ(test, airoha_set_macaddr(gdm, mac_last), 0);
	KUNIT_EXPECT_EQ(test, fake_reg[0x48 / 4], 0xffffff);

	t->soc.version = en7581;
	KUNIT_EXPECT_EQ(test, airoha_set_macaddr(gdm, mac_router), 0);
	KUNIT_EXPECT_EQ(test, fake_reg[0x48 / 4], 0x334455);
	t->soc.version = en7523;
}

/* What the file "guard" says */
static void ppe_test_guard_says(struct kunit *test, const char *text)
{
	struct ppe_test *t = test->priv;
	struct seq_file m = { .size = 100, .private = t->eth.ppe };

	m.buf = kunit_kzalloc(test, m.size, GFP_KERNEL);
	KUNIT_ASSERT_NOT_NULL(test, m.buf);
	airoha_ppe_debugfs_guard_show(&m, NULL);
	KUNIT_EXPECT_STREQ(test, m.buf, text);
}

static void ppe_test_guard(struct kunit *test)
{
	struct flow_offload *flow = ppe_test_flow(test, AF_INET, 5000);
	struct ppe_test *t = test->priv;
	u8 *foe;

	ppe_test_guard_says(test, "no table yet\n");

	/* the last entry of the table is not part of the guard */
	ppe_test_add(test, flow);
	ppe_test_rx(test, flow, 0, 0x7fff);
	KUNIT_EXPECT_EQ(test, ppe_test_state(t, 0x7fff), AIROHA_FOE_STATE_BIND);
	ppe_test_guard_says(test, "intact from 0x145000 to 0x27ffff\n");

	/* a PPE that puts entry n at n * 80 bytes, as the AN7552 does */
	foe = t->eth.ppe->foe;
	KUNIT_EXPECT_EQ(test, FIELD_GET(AIROHA_FOE_IB1_BIND_STATE,
					*(u32 *)(foe + 0x7fff * PPE_ENTRY_SIZE)),
			AIROHA_FOE_STATE_INVALID);
	memset(foe + 0x5000 * PPE_ENTRY_SIZE, 0, PPE_ENTRY_SIZE);
	ppe_test_guard_says(test, "CHANGED from 0x190000 to 0x19004f\n");
	memset(foe + 0x7fff * PPE_ENTRY_SIZE, 0, PPE_ENTRY_SIZE);
	ppe_test_guard_says(test, "CHANGED from 0x190000 to 0x27ffff\n");
}

static void ppe_test_registers(struct kunit *test)
{
	struct ppe_test *t = test->priv;
	int i;

	ppe_test_add(test, ppe_test_flow(test, AF_INET, 5000));

	KUNIT_EXPECT_TRUE(test, airoha_ppe_is_enabled(&t->eth, 0));
	/* 256 entries of 80 bytes in the SRAM, 16384 in the DRAM */
	KUNIT_EXPECT_EQ(test, fake_reg[REG_PPE_TB_CFG(0) / 4], 0xee403fbc);
	KUNIT_EXPECT_EQ(test, fake_reg[REG_PPE_TB_BASE(0) / 4],
			0x80000000 + SRAM_ENTRIES * PPE_ENTRY_SIZE);
	/* 1500 + 14: the tags do not count, measured on the router */
	KUNIT_EXPECT_EQ(test, fake_reg[REG_PPE_MTU(0, 1) / 4] >> 16, 1514);
	for (i = 0; i < SRAM_ENTRIES; i++)
		KUNIT_EXPECT_EQ(test, ppe_test_state(t, i), AIROHA_FOE_STATE_INVALID);
}

static void ppe_test_bind_ipv4(struct kunit *test)
{
	struct flow_offload *flow = ppe_test_flow(test, AF_INET, 5000);
	struct ppe_test *t = test->priv;
	struct airoha_foe_entry *hwe;

	ppe_test_add(test, flow);
	KUNIT_ASSERT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 2);

	/* out through an empty entry of the SRAM, back through a counting one
	 * of the DRAM
	 */
	ppe_test_set_state(t, 5, AIROHA_FOE_STATE_INVALID);
	ppe_test_rx(test, flow, 0, 5);
	ppe_test_set_state(t, DRAM_ENTRIES + 7, AIROHA_FOE_STATE_UNBIND);
	ppe_test_rx(test, flow, 1, DRAM_ENTRIES + 7);

	hwe = (void *)ppe_test_entry(t, 5);
	KUNIT_ASSERT_EQ(test, ppe_test_state(t, 5), AIROHA_FOE_STATE_BIND);
	KUNIT_EXPECT_TRUE(test, hwe->ib1 & AIROHA_FOE_IB1_BIND_UDP);
	KUNIT_EXPECT_TRUE(test, hwe->ib1 & AIROHA_FOE_IB1_BIND_TTL);
	KUNIT_EXPECT_EQ(test, hwe->ipv4.orig_tuple.src_ip, IP_PC);
	KUNIT_EXPECT_EQ(test, hwe->ipv4.orig_tuple.dest_ip, IP_SERVER);
	KUNIT_EXPECT_EQ(test, hwe->ipv4.orig_tuple.src_port, 5000);
	KUNIT_EXPECT_EQ(test, hwe->ipv4.orig_tuple.dest_port, 443);
	KUNIT_EXPECT_EQ(test, hwe->ipv4.new_tuple.src_ip, IP_WAN);
	KUNIT_EXPECT_EQ(test, hwe->ipv4.new_tuple.dest_ip, IP_SERVER);
	KUNIT_EXPECT_EQ(test, hwe->ipv4.new_tuple.src_port, 6000);
	KUNIT_EXPECT_EQ(test, hwe->ipv4.new_tuple.dest_port, 443);
	KUNIT_EXPECT_EQ(test, hwe->ipv4.l2.common.dest_mac_hi, 0x02667788);
	KUNIT_EXPECT_EQ(test, hwe->ipv4.l2.common.dest_mac_lo, 0x99aa);
	KUNIT_EXPECT_EQ(test, hwe->ipv4.l2.common.src_mac_hi, 0x02112233);
	KUNIT_EXPECT_EQ(test, hwe->ipv4.l2.src_mac_lo, 0x4455);
	KUNIT_EXPECT_EQ(test, FIELD_GET(AIROHA_FOE_IB2_PSE_PORT, hwe->ipv4.ib2), 1);
	/* the only group of counters there is */
	KUNIT_EXPECT_EQ(test, FIELD_GET(AIROHA_FOE_IB2_PORT_AG, hwe->ipv4.ib2), 0);

	hwe = (void *)ppe_test_entry(t, DRAM_ENTRIES + 7);
	KUNIT_ASSERT_EQ(test, ppe_test_state(t, DRAM_ENTRIES + 7), AIROHA_FOE_STATE_BIND);
	KUNIT_EXPECT_EQ(test, hwe->ipv4.orig_tuple.dest_ip, IP_WAN);
	KUNIT_EXPECT_EQ(test, hwe->ipv4.new_tuple.dest_ip, IP_PC);
	KUNIT_EXPECT_EQ(test, hwe->ipv4.new_tuple.dest_port, 5000);

	/* the end of the flow frees both */
	flow_offload_teardown(flow);
	nf_flow_table_gc_run(&t->table);
	nf_flow_table_offload_flush(&t->table);
	KUNIT_EXPECT_EQ(test, ppe_test_state(t, 5), AIROHA_FOE_STATE_INVALID);
	KUNIT_EXPECT_EQ(test, ppe_test_state(t, DRAM_ENTRIES + 7), AIROHA_FOE_STATE_INVALID);
	KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 0);
}

static void ppe_test_bind_ipv6(struct kunit *test)
{
	struct flow_offload *flow = ppe_test_flow(test, AF_INET6, 5000);
	struct ppe_test *t = test->priv;
	struct airoha_foe_entry *hwe = (void *)ppe_test_entry(t, 9);

	ppe_test_add(test, flow);
	ppe_test_rx(test, flow, 0, 9);

	KUNIT_ASSERT_EQ(test, ppe_test_state(t, 9), AIROHA_FOE_STATE_BIND);
	KUNIT_EXPECT_EQ(test, hwe->ipv6.src_ip[0], 0x20010db8);
	KUNIT_EXPECT_EQ(test, hwe->ipv6.src_ip[3], 0x10);
	KUNIT_EXPECT_EQ(test, hwe->ipv6.dest_ip[3], 0x20);
	KUNIT_EXPECT_EQ(test, hwe->ipv6.l2.dest_mac_hi, 0x02667788);
	KUNIT_EXPECT_EQ(test, hwe->ipv6.l2.src_mac_hi, 0x02112233);
	/* the very last word, it needs entries of 80 bytes */
	KUNIT_EXPECT_EQ(test, hwe->ipv6.src_mac_lo, 0x4455);
	KUNIT_EXPECT_EQ(test, ppe_test_entry(t, 9)[19], 0x44550000);
	KUNIT_EXPECT_EQ(test, FIELD_GET(AIROHA_FOE_IB2_PORT_AG, hwe->ipv6.ib2), 0);
}

static void ppe_test_pppoe_vlan(struct kunit *test)
{
	struct flow_offload *flow = ppe_test_flow(test, AF_INET, 5000);
	struct flow_offload_tuple *back = &flow->tuplehash[1].tuple;
	struct ppe_test *t = test->priv;
	struct airoha_foe_entry *hwe = (void *)ppe_test_entry(t, 5);

	back->encap[0].id = 0x1234;
	back->encap[0].proto = htons(ETH_P_PPP_SES);
	back->encap[1].id = 35;
	back->encap[1].proto = htons(ETH_P_8021Q);
	back->encap_num = 2;
	ppe_test_add(test, flow);
	ppe_test_rx(test, flow, 0, 5);

	KUNIT_ASSERT_EQ(test, ppe_test_state(t, 5), AIROHA_FOE_STATE_BIND);
	KUNIT_EXPECT_TRUE(test, hwe->ib1 & AIROHA_FOE_IB1_BIND_PPPOE);
	KUNIT_EXPECT_EQ(test, FIELD_GET(AIROHA_FOE_IB1_BIND_VLAN_LAYER, hwe->ib1), 1);
	KUNIT_EXPECT_EQ(test, hwe->ipv4.l2.pppoe_id, 0x1234);
	KUNIT_EXPECT_EQ(test, hwe->ipv4.l2.common.vlan1, 35);
	KUNIT_EXPECT_EQ(test, hwe->ipv4.l2.common.etype, ETH_P_PPP_SES);
}

/* Out through a socket of the switch, as all of the router's are */
static void ppe_test_switch_port(struct kunit *test, bool pppoe, bool vlan)
{
	struct flow_offload *flow = ppe_test_flow(test, AF_INET, 5000);
	struct flow_offload_tuple *back = &flow->tuplehash[1].tuple;
	struct ppe_test *t = test->priv;
	struct airoha_foe_entry *hwe = (void *)ppe_test_entry(t, 5);

	ppe_test_to(&flow->tuplehash[0].tuple, fake_lan, mac_isp);
	if (pppoe) {
		back->encap[back->encap_num].id = 0x1234;
		back->encap[back->encap_num++].proto = htons(ETH_P_PPP_SES);
	}
	if (vlan) {
		back->encap[back->encap_num].id = 35;
		back->encap[back->encap_num++].proto = htons(ETH_P_8021Q);
	}
	ppe_test_add(test, flow);
	ppe_test_rx(test, flow, 0, 5);

	KUNIT_ASSERT_EQ(test, ppe_test_state(t, 5), AIROHA_FOE_STATE_BIND);
	/* the tag for the switch: bit 3 for port 3, bit 15 always, like stock */
	KUNIT_EXPECT_EQ(test, hwe->ipv4.l2.common.etype, 0x8008);
	KUNIT_EXPECT_EQ(test, FIELD_GET(AIROHA_FOE_IB1_BIND_VLAN_LAYER, hwe->ib1), vlan);
	KUNIT_EXPECT_EQ(test, hwe->ipv4.l2.common.vlan1, vlan ? 35 : 0);
	KUNIT_EXPECT_EQ(test, !!(hwe->ib1 & AIROHA_FOE_IB1_BIND_PPPOE), pppoe);
	KUNIT_EXPECT_EQ(test, hwe->ipv4.l2.pppoe_id, pppoe ? 0x1234 : 0);
	KUNIT_EXPECT_EQ(test, FIELD_GET(AIROHA_FOE_IB2_PSE_PORT, hwe->ipv4.ib2), 1);
	KUNIT_EXPECT_EQ(test, FIELD_GET(AIROHA_FOE_IB2_NBQ, hwe->ipv4.ib2), 3);
	KUNIT_EXPECT_EQ(test, FIELD_GET(AIROHA_FOE_CHANNEL, hwe->ipv4.data), 3);
}

static void ppe_test_switch_plain(struct kunit *test)
{
	ppe_test_switch_port(test, false, false);
}

static void ppe_test_switch_vlan(struct kunit *test)
{
	ppe_test_switch_port(test, false, true);
}

static void ppe_test_switch_pppoe(struct kunit *test)
{
	ppe_test_switch_port(test, true, false);
}

static void ppe_test_switch_pppoe_vlan(struct kunit *test)
{
	ppe_test_switch_port(test, true, true);
}

static void ppe_test_foreign_entry(struct kunit *test)
{
	struct flow_offload *a = ppe_test_flow(test, AF_INET, 5000);
	struct flow_offload *b = ppe_test_flow(test, AF_INET, 5001);
	struct ppe_test *t = test->priv;
	struct airoha_foe_entry *hwe = (void *)ppe_test_entry(t, 5);
	struct airoha_foe_entry *other = (void *)ppe_test_entry(t, 6);

	ppe_test_add(test, a);
	ppe_test_add(test, b);
	ppe_test_rx(test, a, 0, 5);

	/* a late packet must not take an entry in use from its flow */
	ppe_test_rx(test, b, 0, 5);
	KUNIT_EXPECT_EQ(test, hwe->ipv4.orig_tuple.src_port, 5000);

	/* the entry was dropped and goes to another flow: the first one must
	 * come back somewhere else, and its end must not touch the other
	 */
	ppe_test_set_state(t, 5, AIROHA_FOE_STATE_UNBIND);
	ppe_test_rx(test, b, 0, 5);
	KUNIT_EXPECT_EQ(test, hwe->ipv4.orig_tuple.src_port, 5001);
	ppe_test_rx(test, a, 0, 6);
	KUNIT_ASSERT_EQ(test, ppe_test_state(t, 6), AIROHA_FOE_STATE_BIND);
	KUNIT_EXPECT_EQ(test, other->ipv4.orig_tuple.src_port, 5000);

	/* an index outside of both tables */
	ppe_test_rx(test, a, 1, SRAM_ENTRIES + 3);
	ppe_test_rx(test, a, 1, 0xffff);

	flow_offload_teardown(a);
	nf_flow_table_gc_run(&t->table);
	nf_flow_table_offload_flush(&t->table);
	KUNIT_EXPECT_EQ(test, ppe_test_state(t, 5), AIROHA_FOE_STATE_BIND);
	KUNIT_EXPECT_EQ(test, ppe_test_state(t, 6), AIROHA_FOE_STATE_INVALID);
}

/* Seconds until the kernel gives the flow up */
static int ppe_test_seconds_left(struct flow_offload *flow)
{
	return DIV_ROUND_CLOSEST(nf_flow_timeout_delta(flow->timeout), HZ);
}

/* The chip knows when the last packet of a flow came, but not how many */
static void ppe_test_last_used(struct kunit *test)
{
	struct flow_offload *flow = ppe_test_flow(test, AF_INET, 5000);
	struct nf_conn_counter *count = nf_conn_acct_find(flow->ct)->counter;
	struct ppe_test *t = test->priv;

	fake_reg[REG_FE_FOE_TS / 4] = 100;
	ppe_test_add(test, flow);
	ppe_test_rx(test, flow, 0, 5);
	ppe_test_rx(test, flow, 1, DRAM_ENTRIES + 7);

	/* the last packets 7 s and 4 s ago: 26 s are left of the 30 */
	fake_reg[REG_FE_FOE_TS / 4] = 200;
	ppe_test_forward(t, 5);
	fake_reg[REG_FE_FOE_TS / 4] = 203;
	ppe_test_forward(t, DRAM_ENTRIES + 7);
	fake_reg[REG_FE_FOE_TS / 4] = 207;
	ppe_test_poll(t, flow);
	KUNIT_EXPECT_EQ(test, ppe_test_seconds_left(flow), 26);

	/* nothing for 25 s: the 10 s that ppe_test_poll() gives stay */
	fake_reg[REG_FE_FOE_TS / 4] = 228;
	ppe_test_poll(t, flow);
	KUNIT_EXPECT_EQ(test, ppe_test_seconds_left(flow), 10);
	KUNIT_EXPECT_EQ(test, ppe_test_state(t, 5), AIROHA_FOE_STATE_BIND);

	KUNIT_EXPECT_EQ(test, atomic64_read(&count[IP_CT_DIR_ORIGINAL].packets), 0);
	KUNIT_EXPECT_EQ(test, atomic64_read(&count[IP_CT_DIR_ORIGINAL].bytes), 0);
	KUNIT_EXPECT_EQ(test, atomic64_read(&count[IP_CT_DIR_REPLY].packets), 0);
	KUNIT_EXPECT_EQ(test, atomic64_read(&count[IP_CT_DIR_REPLY].bytes), 0);
}

static void ppe_test_aged(struct kunit *test)
{
	struct flow_offload *flow = ppe_test_flow(test, AF_INET, 5000);
	struct ppe_test *t = test->priv;

	ppe_test_add(test, flow);
	ppe_test_rx(test, flow, 0, 5);
	KUNIT_ASSERT_EQ(test, ppe_test_state(t, 5), AIROHA_FOE_STATE_BIND);

	/* the PPE drops the entry, the next packet gets the flow another one */
	ppe_test_set_state(t, 5, AIROHA_FOE_STATE_INVALID);
	ppe_test_poll(t, flow);
	KUNIT_EXPECT_EQ(test, ppe_test_seconds_left(flow), 10);
	ppe_test_rx(test, flow, 0, 77);
	KUNIT_EXPECT_EQ(test, ppe_test_state(t, 77), AIROHA_FOE_STATE_BIND);
	KUNIT_EXPECT_NE(test, ppe_test_state(t, 5), AIROHA_FOE_STATE_BIND);
}

static void ppe_test_many(struct kunit *test)
{
	struct ppe_test *t = test->priv;
	struct airoha_foe_entry *hwe;
	struct flow_offload *flow;
	int i;

	for (i = 0; i < 70; i++) {
		flow = ppe_test_flow(test, AF_INET, 5000 + i);
		ppe_test_add(test, flow);
		ppe_test_rx(test, flow, 0, i);
	}

	for (i = 0; i < 70; i++) {
		hwe = (void *)ppe_test_entry(t, i);
		KUNIT_EXPECT_EQ(test, ppe_test_state(t, i), AIROHA_FOE_STATE_BIND);
		KUNIT_EXPECT_EQ(test, hwe->ipv4.orig_tuple.src_port, 5000 + i);
	}
}

static void ppe_test_wifi(struct kunit *test)
{
	struct flow_offload *flow = ppe_test_flow(test, AF_INET, 5000);
	struct ppe_test *t = test->priv;

	/* the way back leads to a device that is not ours */
	ppe_test_to(&flow->tuplehash[1].tuple, t->wifi, mac_pc);
	ppe_test_add(test, flow);
	KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 1);

	ppe_test_rx(test, flow, 1, 5);
	KUNIT_EXPECT_NE(test, ppe_test_state(t, 5), AIROHA_FOE_STATE_BIND);
}

static void ppe_test_switched_off(struct kunit *test)
{
	struct flow_offload *old = ppe_test_flow(test, AF_INET, 5000);
	struct flow_offload *new = ppe_test_flow(test, AF_INET, 5001);
	struct ppe_test *t = test->priv;

	ppe_test_add(test, old);
	ppe_test_rx(test, old, 0, 5);
	ppe_test_rx(test, old, 1, DRAM_ENTRIES + 7);
	airoha_ppe_wanted = false;
	ppe_test_add(test, new);
	KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 2);

	/* the old flow reports once more, then the CPU gets its packets */
	ppe_test_forward(t, 5);
	ppe_test_poll(t, old);
	KUNIT_EXPECT_EQ(test, ppe_test_seconds_left(old), 30);
	KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 0);
	KUNIT_EXPECT_EQ(test, ppe_test_state(t, 5), AIROHA_FOE_STATE_INVALID);
	KUNIT_EXPECT_EQ(test, ppe_test_state(t, DRAM_ENTRIES + 7), AIROHA_FOE_STATE_INVALID);
	KUNIT_EXPECT_FALSE(test, test_bit(NF_FLOW_TEARDOWN, &old->flags));
	ppe_test_rx(test, old, 0, 5);
	KUNIT_EXPECT_EQ(test, ppe_test_state(t, 5), AIROHA_FOE_STATE_INVALID);

	/* on again: the kernel offers the flow with one of its next packets */
	airoha_ppe_wanted = true;
	flow_offload_refresh(&t->table, old, true);
	nf_flow_table_offload_flush(&t->table);
	ppe_test_rx(test, old, 0, 5);
	KUNIT_EXPECT_EQ(test, ppe_test_state(t, 5), AIROHA_FOE_STATE_BIND);

	/* off, and the CPU sees packets of one way: the other one must go too */
	airoha_ppe_wanted = false;
	flow_offload_refresh(&t->table, old, true);
	nf_flow_table_offload_flush(&t->table);
	KUNIT_EXPECT_EQ(test, ppe_test_state(t, 5), AIROHA_FOE_STATE_INVALID);
}

/* ---- The firewall is loaded again: a new flow table, and the old one goes ---- */

static struct nf_flowtable *ppe_test_open_table(struct kunit *test)
{
	struct nf_flowtable *table = kunit_kzalloc(test, sizeof(*table), GFP_KERNEL);

	KUNIT_ASSERT_NOT_NULL(test, table);
	table->type = &ppe_test_table;
	table->flags = NF_FLOWTABLE_HW_OFFLOAD | NF_FLOWTABLE_COUNTER;
	write_pnet(&table->net, &init_net);
	KUNIT_ASSERT_EQ(test, nf_flow_table_init(table), 0);
	cancel_delayed_work_sync(&table->gc_work);
	/* the switch has only one way to the driver, for all of its sockets */
	KUNIT_ASSERT_EQ(test, nf_flow_table_offload_setup(table, fake_gdm, FLOW_BLOCK_BIND), 0);
	KUNIT_ASSERT_EQ(test, nf_flow_table_offload_setup(table, fake_lan, FLOW_BLOCK_BIND), 0);

	return table;
}

static void ppe_test_unbind_table(struct kunit *test, struct nf_flowtable *table)
{
	KUNIT_EXPECT_EQ(test, nf_flow_table_offload_setup(table, fake_gdm, FLOW_BLOCK_UNBIND), 0);
	KUNIT_EXPECT_EQ(test, nf_flow_table_offload_setup(table, fake_lan, FLOW_BLOCK_UNBIND), 0);
	KUNIT_EXPECT_TRUE(test, list_empty(&table->flow_block.cb_list));
}

/* What nf_tables does with it after the unbind, when nobody looks at it any more */
static void ppe_test_free_table(struct nf_flowtable *table)
{
	nf_flow_table_free(table);
}

static struct flow_offload *ppe_test_table_flow(struct kunit *test, struct nf_flowtable *table,
						u16 port)
{
	struct flow_offload *flow = ppe_test_flow(test, AF_INET, port);

	KUNIT_ASSERT_EQ(test, flow_offload_add(table, flow), 0);
	nf_flow_table_offload_flush(table);

	return flow;
}

static void ppe_test_offer(struct nf_flowtable *table, struct flow_offload *flow)
{
	flow_offload_refresh(table, flow, true);
	nf_flow_table_offload_flush(table);
}

/* A packet of a download comes from the server. Returns whether the PPE takes it,
 * and to which client. All others go to the CPU, which looks after them.
 */
static bool ppe_test_download(struct kunit *test, struct flow_offload *flow, u32 hw_idx,
			      u32 *client)
{
	struct ppe_test *t = test->priv;
	struct flow_offload_tuple *tuple = &flow->tuplehash[1].tuple;
	struct airoha_foe_entry *hwe = (void *)ppe_test_entry(t, hw_idx);

	if (ppe_test_state(t, hw_idx) != AIROHA_FOE_STATE_BIND) {
		ppe_test_rx(test, flow, 1, hw_idx);
		return false;
	}

	KUNIT_EXPECT_EQ(test, hwe->ipv4.orig_tuple.dest_ip, ntohl(tuple->dst_v4.s_addr));
	KUNIT_EXPECT_EQ(test, hwe->ipv4.orig_tuple.dest_port, ntohs(tuple->dst_port));
	*client = hwe->ipv4.new_tuple.dest_ip;
	ppe_test_forward(t, hw_idx);

	return true;
}

static void ppe_test_reload(struct kunit *test)
{
	static const u32 at[] = { 5, DRAM_ENTRIES + 7 };
	struct nf_flowtable *old = ppe_test_open_table(test), *new;
	struct flow_offload *flow, *waiting, *again;
	u32 before[ENTRY_WORDS], client = 0;
	struct ppe_test *t = test->priv;
	int i;

	for (i = 0; i < ARRAY_SIZE(at); i++) {
		fake_reg[REG_FE_FOE_TS / 4] = 100;
		flow = ppe_test_table_flow(test, old, 5000);
		waiting = ppe_test_table_flow(test, old, 5001);
		KUNIT_EXPECT_FALSE(test, ppe_test_download(test, flow, at[i], &client));
		memcpy(before, ppe_test_entry(t, at[i]), PPE_ENTRY_SIZE);
		KUNIT_ASSERT_TRUE(test, ppe_test_download(test, flow, at[i], &client));
		KUNIT_EXPECT_EQ(test, client, IP_PC);
		ppe_test_rx(test, flow, 0, 6);
		KUNIT_ASSERT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 4);

		/* the new table comes before the old one goes */
		new = ppe_test_open_table(test);
		KUNIT_EXPECT_TRUE(test, ppe_test_download(test, flow, at[i], &client));
		ppe_test_unbind_table(test, old);

		/* nothing is left that nobody can end */
		KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 0);
		KUNIT_EXPECT_TRUE(test, hlist_empty(&t->eth.ppe->pending_flows));
		KUNIT_EXPECT_NE(test, ppe_test_state(t, at[i]), AIROHA_FOE_STATE_BIND);
		KUNIT_EXPECT_NE(test, ppe_test_state(t, 6), AIROHA_FOE_STATE_BIND);

		/* The next packets go to the CPU. As long as the new table does
		 * not know the download, that is all: the old flow and one that
		 * waited do not come back.
		 */
		KUNIT_EXPECT_FALSE(test, ppe_test_download(test, flow, at[i], &client));
		ppe_test_offer(old, flow);
		ppe_test_offer(old, waiting);
		KUNIT_EXPECT_FALSE(test, ppe_test_download(test, flow, at[i], &client));
		KUNIT_EXPECT_FALSE(test, ppe_test_download(test, waiting, 8, &client));
		KUNIT_EXPECT_NE(test, ppe_test_state(t, 8), AIROHA_FOE_STATE_BIND);

		/* then the PPE goes on with it as before */
		again = ppe_test_table_flow(test, new, 5000);
		KUNIT_EXPECT_FALSE(test, ppe_test_download(test, again, at[i], &client));
		KUNIT_EXPECT_MEMEQ(test, ppe_test_entry(t, at[i]), before, PPE_ENTRY_SIZE);
		KUNIT_EXPECT_TRUE(test, ppe_test_download(test, again, at[i], &client));
		KUNIT_EXPECT_EQ(test, client, IP_PC);

		/* and does not notice how the old table is freed */
		ppe_test_free_table(old);
		KUNIT_EXPECT_TRUE(test, ppe_test_download(test, again, at[i], &client));
		KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 2);

		/* its end is the end in the hardware, too */
		flow_offload_teardown(again);
		nf_flow_table_gc_run(new);
		nf_flow_table_offload_flush(new);
		KUNIT_EXPECT_NE(test, ppe_test_state(t, at[i]), AIROHA_FOE_STATE_BIND);
		old = new;
	}

	ppe_test_unbind_table(test, old);
	ppe_test_free_table(old);
}

/* The download ends during the reload, and its NAT port goes to another client
 * that talks to the same server
 */
static void ppe_test_reload_port(struct kunit *test)
{
	struct nf_flowtable *old = ppe_test_open_table(test), *new;
	struct ppe_test *t = test->priv;
	struct flow_offload *flow;
	u32 client = 0;

	flow = ppe_test_table_flow(test, old, 5000);
	ppe_test_download(test, flow, 5, &client);
	KUNIT_ASSERT_TRUE(test, ppe_test_download(test, flow, 5, &client));

	new = ppe_test_open_table(test);
	ppe_test_unbind_table(test, old);
	ppe_test_free_table(old);

	flow = ppe_test_flow(test, AF_INET, 5000);
	flow->tuplehash[0].tuple.src_v4.s_addr = htonl(IP_PC + 1);
	flow->ct->tuplehash[0].tuple.src.u3.ip = htonl(IP_PC + 1);
	KUNIT_ASSERT_EQ(test, flow_offload_add(new, flow), 0);
	nf_flow_table_offload_flush(new);
	client = 0;
	ppe_test_download(test, flow, 5, &client);
	KUNIT_EXPECT_TRUE(test, ppe_test_download(test, flow, 5, &client));
	KUNIT_EXPECT_EQ(test, client, IP_PC + 1);

	ppe_test_unbind_table(test, new);
	ppe_test_free_table(new);
	KUNIT_EXPECT_NE(test, ppe_test_state(t, 5), AIROHA_FOE_STATE_BIND);
}

/* What stays: a table that only loses one socket, and the flows of another table,
 * at the latest with the next offer of the kernel
 */
static void ppe_test_reload_others(struct kunit *test)
{
	struct nf_flowtable *a = ppe_test_open_table(test), *b = ppe_test_open_table(test);
	struct flow_offload *flows[80], *other;
	struct ppe_test *t = test->priv;
	u32 client;
	int i;

	other = ppe_test_table_flow(test, b, 7000);
	ppe_test_download(test, other, 200, &client);
	for (i = 0; i < ARRAY_SIZE(flows); i++) {
		flows[i] = ppe_test_table_flow(test, a, 5000 + i);
		ppe_test_download(test, flows[i], i, &client);
	}
	KUNIT_ASSERT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 2 + 2 * ARRAY_SIZE(flows));

	KUNIT_EXPECT_EQ(test, nf_flow_table_offload_setup(a, fake_lan, FLOW_BLOCK_UNBIND), 0);
	KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 2 + 2 * ARRAY_SIZE(flows));
	KUNIT_EXPECT_TRUE(test, ppe_test_download(test, flows[0], 0, &client));

	/* many at once: none may be missed */
	KUNIT_EXPECT_EQ(test, nf_flow_table_offload_setup(a, fake_gdm, FLOW_BLOCK_UNBIND), 0);
	for (i = 0; i < ARRAY_SIZE(flows); i++)
		KUNIT_EXPECT_NE(test, ppe_test_state(t, i), AIROHA_FOE_STATE_BIND);

	ppe_test_offer(b, other);
	ppe_test_download(test, other, 200, &client);
	KUNIT_EXPECT_TRUE(test, ppe_test_download(test, other, 200, &client));
	KUNIT_EXPECT_EQ(test, client, IP_PC);
	KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 2);

	ppe_test_free_table(a);
	ppe_test_unbind_table(test, b);
	ppe_test_free_table(b);
}

static void ppe_test_stuck(struct kunit *test)
{
	struct flow_offload *flow = ppe_test_flow(test, AF_INET, 5000);
	struct ppe_test *t = test->priv;

	/* the SRAM does not answer: the PPE must stay off and take no flows */
	fake_sram_stuck = true;
	ppe_test_add(test, flow);
	KUNIT_EXPECT_FALSE(test, airoha_ppe_is_enabled(&t->eth, 0));
	KUNIT_EXPECT_FALSE(test, t->eth.ppe->no_npu_ready);
	KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 0);
	/* and nobody tries again for the next flow */
	KUNIT_EXPECT_FALSE(test, airoha_ppe_wanted);
	ppe_test_rx(test, flow, 0, 5);
	ppe_test_poll(t, flow);
	KUNIT_EXPECT_NE(test, ppe_test_state(t, 5), AIROHA_FOE_STATE_BIND);
	KUNIT_EXPECT_LT(test, airoha_ppe_offload_setup(&t->eth), 0);

	/* only when it is switched on again */
	fake_sram_stuck = false;
	airoha_ppe_wanted = true;
	flow_offload_refresh(&t->table, flow, true);
	nf_flow_table_offload_flush(&t->table);
	KUNIT_EXPECT_TRUE(test, airoha_ppe_is_enabled(&t->eth, 0));
	KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 2);
}

static void ppe_test_no_memory(struct kunit *test)
{
	struct ppe_test *t = test->priv;

	fake_no_memory = true;
	ppe_test_add(test, ppe_test_flow(test, AF_INET, 5000));
	KUNIT_EXPECT_FALSE(test, airoha_ppe_is_enabled(&t->eth, 0));
	KUNIT_EXPECT_FALSE(test, airoha_ppe_wanted);
	KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 0);
	ppe_test_guard_says(test, "no table yet\n");
}

/* The other chips must do as before: nothing without an NPU */
static void ppe_test_en7581(struct kunit *test)
{
	struct ppe_test *t = test->priv;

	t->soc.version = en7581;
	airoha_ppe_wanted = false;
	ppe_test_add(test, ppe_test_flow(test, AF_INET, 5000));
	KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 0);
	KUNIT_EXPECT_EQ(test, fake_reg[REG_PPE_GLO_CFG(0) / 4], 0x3c);
}

#ifdef HAVE_WIFI
/* The entries for flows by wire, word by word as the driver wrote them before it
 * knew of WiFi: IPv4, IPv6, through a socket of the switch, and that with PPPoE
 * and a VLAN. Only bit 15 of the tag for the switch in the last one is newer.
 */
static const u32 wired_entries[4][ENTRY_WORDS] = {
	{
		0x61000064, 0xc0a8010a, 0xc6336407, 0x138801bb,
		0x00000220, 0xcb007102, 0xc6336407, 0x177001bb,
		0x00000000, 0x00000000, 0x007f0800, 0x08000000,
		0x02667788, 0x99aa0000, 0x02112233, 0x44550000,
	}, {
		0x6b000064, 0x20010db8, 0x00000001, 0x00000000,
		0x00000010, 0x20010db8, 0x00000002, 0x00000000,
		0x00000020, 0x138901bb, 0x00000000, 0x00000000,
		0x00000000, 0x007f0800, 0x00000220, 0x86dd0000,
		0x02667788, 0x99aa0000, 0x02112233, 0x44550000,
	}, {
		0x61000064, 0xc0a8010a, 0xc6336407, 0x138a01bb,
		0x00000223, 0xcb007102, 0xc6336407, 0x177201bb,
		0x00000000, 0x00000000, 0x007f1800, 0x80080000,
		0x02667788, 0x99aa0000, 0x02112233, 0x44550000,
	}, {
		0x61510064, 0xc0a8010a, 0xc6336407, 0x138b01bb,
		0x00000223, 0xcb007102, 0xc6336407, 0x177301bb,
		0x00000000, 0x00000000, 0x007f1800, 0x80080023,
		0x02667788, 0x99aa0000, 0x02112233, 0x44551234,
	},
};

static void ppe_test_wired_entries(struct kunit *test, u32 hw_idx)
{
	struct ppe_test *t = test->priv;
	int c;

	fake_reg[REG_FE_FOE_TS / 4] = 100;
	for (c = 0; c < ARRAY_SIZE(wired_entries); c++) {
		struct flow_offload *flow = ppe_test_flow(test, c == 1 ? AF_INET6 : AF_INET, 5000 + c);
		struct flow_offload_tuple *back = &flow->tuplehash[1].tuple;

		if (c >= 2)
			ppe_test_to(&flow->tuplehash[0].tuple, fake_lan, mac_isp);
		if (c == 3) {
			back->encap[0].id = 0x1234;
			back->encap[0].proto = htons(ETH_P_PPP_SES);
			back->encap[1].id = 35;
			back->encap[1].proto = htons(ETH_P_8021Q);
			back->encap_num = 2;
		}
		ppe_test_add(test, flow);
		ppe_test_rx(test, flow, 0, hw_idx + c);
		KUNIT_EXPECT_MEMEQ(test, ppe_test_entry(t, hw_idx + c), wired_entries[c],
				   PPE_ENTRY_SIZE);

		/* nothing to rest for: the entry is free for the next flow at once */
		flow_offload_teardown(flow);
		nf_flow_table_gc_run(&t->table);
		nf_flow_table_offload_flush(&t->table);
	}
}

static const u8 mac_phone[] = { 0x02, 0x01, 0x02, 0x03, 0x04, 0x05 };
static const u8 mac_tv[] = { 0x02, 0x01, 0x02, 0x03, 0x04, 0x06 };
static const u8 mac_guest[] = { 0x02, 0x01, 0x02, 0x03, 0x04, 0x07 };

static struct fake_station *ppe_test_station(int i, const u8 *mac, u8 idx, u8 queue,
					     u16 wcid, u8 bss)
{
	struct fake_station *sta = &fake_stations[i];

	ether_addr_copy(sta->mac, mac);
	sta->info = (struct airoha_wdma_info) {
		.idx = idx, .queue = queue, .wcid = wcid, .bss = bss,
	};
	sta->there = true;

	return sta;
}

/* A flow whose way back leads to a WiFi station */
static struct flow_offload *ppe_test_wifi_flow(struct kunit *test, u8 family, u16 port,
					       const u8 *mac)
{
	struct flow_offload *flow = ppe_test_flow(test, family, port);
	struct ppe_test *t = test->priv;

	ppe_test_to(&flow->tuplehash[1].tuple, t->wifi, mac);
	ppe_test_add(test, flow);

	return flow;
}

static int ppe_test_wifi_switch(const char *val)
{
	return airoha_ppe_wifi_set(val, &__param_ppe_wifi);
}

/* How many entries in the real table make the PPE send to this station */
static int ppe_test_sending(struct ppe_test *t, u8 idx, u16 wcid)
{
	int n = 0;
	u32 i;

	for (i = 0; i < SRAM_ENTRIES + DRAM_ENTRIES; i++) {
		u32 hw_idx = i < SRAM_ENTRIES ? i : i - SRAM_ENTRIES + DRAM_ENTRIES;
		u32 *e = ppe_test_entry(t, hw_idx);
		bool ipv6 = (e[0] >> 25 & 7) >= 5;
		u32 ib2 = e[ipv6 ? 14 : 4], station = e[ipv6 ? 15 : 11] >> 22;

		if (ppe_test_state(t, hw_idx) >= AIROHA_FOE_STATE_BIND &&
		    (ib2 >> 5 & 0xf) == 3 && (ib2 & 0x1f) / 2 == idx &&
		    (wcid == 0xffff || station == wcid))
			n++;
	}

	return n;
}

static const struct {
	struct airoha_wdma_info info;
	u32 ib2, data, station;
} wifi_entries[] = {
	{ { .idx = 0, .queue = 0, .wcid = 0, .bss = 0 }, 0x260, 0x007f3000, 0x00000000 },
	{ { .idx = 0, .queue = 1, .wcid = 17, .bss = 5 }, 0x261, 0x007f3800, 0x04450000 },
	{ { .idx = 1, .queue = 0, .wcid = 255, .bss = 63 }, 0x262, 0x007f4000, 0x3fff0000 },
	{ { .idx = 1, .queue = 1, .wcid = 128, .bss = 1 }, 0x263, 0x007f4800, 0x20010000 },
};

static void ppe_test_wifi_ipv4(struct kunit *test)
{
	struct ppe_test *t = test->priv;
	int i;

	KUNIT_ASSERT_EQ(test, ppe_test_wifi_switch("Y"), 0);
	fake_reg[REG_FE_FOE_TS / 4] = 100;
	for (i = 0; i < ARRAY_SIZE(wifi_entries); i++) {
		struct flow_offload *flow;
		const u32 want[ENTRY_WORDS] = {
			0x61000064, 0xc6336407, 0xcb007102, 0x01bb0000 | (6000 + i),
			wifi_entries[i].ib2, 0xc6336407, 0xc0a8010a, 0x01bb0000 | (5000 + i),
			0, 0, wifi_entries[i].data, wifi_entries[i].station,
			0x02010203, 0x04050000, 0x02112233, 0x44550000,
		};

		ppe_test_station(0, mac_phone, wifi_entries[i].info.idx, wifi_entries[i].info.queue,
				 wifi_entries[i].info.wcid, wifi_entries[i].info.bss);
		fake_lookups = 0;
		flow = ppe_test_wifi_flow(test, AF_INET, 5000 + i, mac_phone);
		/* one direction leads to WiFi, and one question is enough */
		KUNIT_EXPECT_EQ(test, fake_lookups, 1);
		ppe_test_rx(test, flow, 1, 5 + i);
		KUNIT_EXPECT_MEMEQ(test, ppe_test_entry(t, 5 + i), want, PPE_ENTRY_SIZE);
		KUNIT_EXPECT_EQ(test, ((u16 *)ppe_test_entry(t, 5 + i))[0x2e / 2],
				wifi_entries[i].station >> 16);

		/* the other direction goes by wire as ever */
		ppe_test_rx(test, flow, 0, DRAM_ENTRIES + i);
		KUNIT_EXPECT_EQ(test, ppe_test_entry(t, DRAM_ENTRIES + i)[4], 0x220);
		KUNIT_EXPECT_EQ(test, ppe_test_entry(t, DRAM_ENTRIES + i)[11], 0x08000000);
	}
	ppe_test_guard_says(test, "intact from 0x145000 to 0x27ffff\n");
}

static void ppe_test_wifi_ipv6(struct kunit *test)
{
	struct ppe_test *t = test->priv;
	int i;

	KUNIT_ASSERT_EQ(test, ppe_test_wifi_switch("Y"), 0);
	fake_reg[REG_FE_FOE_TS / 4] = 100;
	for (i = 0; i < ARRAY_SIZE(wifi_entries); i++) {
		struct flow_offload *flow;
		const u32 want[ENTRY_WORDS] = {
			0x6b000064, 0x20010db8, 2, 0, 0x20, 0x20010db8, 1, 0, 0x10,
			0x01bb0000 | (5000 + i), 0, 0, 0,
			wifi_entries[i].data, wifi_entries[i].ib2, wifi_entries[i].station,
			0x02010203, 0x04050000, 0x02112233, 0x44550000,
		};

		ppe_test_station(0, mac_phone, wifi_entries[i].info.idx, wifi_entries[i].info.queue,
				 wifi_entries[i].info.wcid, wifi_entries[i].info.bss);
		fake_lookups = 0;
		flow = ppe_test_wifi_flow(test, AF_INET6, 5000 + i, mac_phone);
		KUNIT_EXPECT_EQ(test, fake_lookups, 1);
		ppe_test_rx(test, flow, 1, DRAM_ENTRIES + 5 + i);
		KUNIT_EXPECT_MEMEQ(test, ppe_test_entry(t, DRAM_ENTRIES + 5 + i), want,
				   PPE_ENTRY_SIZE);
		KUNIT_EXPECT_EQ(test, ((u16 *)ppe_test_entry(t, DRAM_ENTRIES + 5 + i))[0x3e / 2],
				wifi_entries[i].station >> 16);
	}
}

/* The second switch: nobody is even asked about the stations while it is off */
static void ppe_test_wifi_off(struct kunit *test)
{
	struct ppe_test *t = test->priv;
	struct flow_offload *flow;

	KUNIT_EXPECT_TRUE(test, switches_off);
	ppe_test_station(0, mac_phone, 0, 0, 5, 1);
	flow = ppe_test_wifi_flow(test, AF_INET, 5000, mac_phone);
	ppe_test_rx(test, flow, 1, 5);
	KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 1);
	KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 0, AIROHA_PPE_WCID_ALL), 0);
	KUNIT_EXPECT_EQ(test, fake_lookups, 0);
	ppe_test_wired_entries(test, 20);
	KUNIT_EXPECT_FALSE(test, t->eth.ppe->wdma_used);

	/* a flush has nothing to do then and leaves the hardware alone */
	fake_sram_stuck = true;
	KUNIT_EXPECT_EQ(test, airoha_ppe_wdma_flush(0, 5), 0);
	KUNIT_EXPECT_EQ(test, airoha_ppe_wdma_flush(1, AIROHA_PPE_WCID_ALL), 0);
	KUNIT_EXPECT_EQ(test, airoha_ppe_wdma_flush(2, 5), -EINVAL);
	fake_sram_stuck = false;

	/* without the first switch the second one does nothing */
	airoha_ppe_wanted = false;
	KUNIT_ASSERT_EQ(test, ppe_test_wifi_switch("Y"), 0);
	flow_offload_refresh(&t->table, flow, true);
	nf_flow_table_offload_flush(&t->table);
	KUNIT_EXPECT_EQ(test, fake_lookups, 0);
	KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 0);
}

static void ppe_test_wifi_wired(struct kunit *test)
{
	struct ppe_test *t = test->priv;
	struct flow_offload *flow;

	KUNIT_ASSERT_EQ(test, ppe_test_wifi_switch("Y"), 0);
	ppe_test_wired_entries(test, 20);
	KUNIT_EXPECT_FALSE(test, t->eth.ppe->wdma_used);

	/* and the same next to a flow to WiFi */
	ppe_test_station(0, mac_phone, 0, 0, 5, 1);
	flow = ppe_test_wifi_flow(test, AF_INET, 6000, mac_phone);
	ppe_test_rx(test, flow, 1, 5);
	ppe_test_wired_entries(test, 20);
	ppe_test_wired_entries(test, DRAM_ENTRIES + 20);
	KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 0, 5), 1);
}

/* What does not fit an entry stays in software */
static void ppe_test_wifi_refused(struct kunit *test)
{
	static const struct airoha_wdma_info no[] = {
		{ .idx = 2 }, { .queue = 2 }, { .wcid = 256 }, { .wcid = 0x3ff }, { .bss = 64 },
	};
	struct airoha_flow_data data = { .eth.h_dest = { 2 } };
	struct ppe_test *t = test->priv;
	struct airoha_foe_entry hwe;
	struct flow_offload *flow;
	int i;

	KUNIT_ASSERT_EQ(test, ppe_test_wifi_switch("Y"), 0);
	for (i = 0; i < ARRAY_SIZE(no); i++) {
		ppe_test_station(0, mac_phone, no[i].idx, no[i].queue, no[i].wcid, no[i].bss);
		flow = ppe_test_wifi_flow(test, AF_INET, 5000 + i, mac_phone);
		ppe_test_rx(test, flow, 1, 5 + i);
		KUNIT_EXPECT_NE(test, ppe_test_state(t, 5 + i), AIROHA_FOE_STATE_BIND);
	}

	/* a station that is not known */
	fake_stations[0].there = false;
	flow = ppe_test_wifi_flow(test, AF_INET, 5100, mac_phone);
	ppe_test_rx(test, flow, 1, 5);
	KUNIT_EXPECT_NE(test, ppe_test_state(t, 5), AIROHA_FOE_STATE_BIND);

	/* headers in front of the packet, and flows of a bridge */
	ppe_test_station(0, data.eth.h_dest, 0, 0, 5, 1);
	KUNIT_EXPECT_EQ(test, airoha_ppe_foe_entry_prepare(&t->eth, &hwe, t->wifi,
			PPE_PKT_TYPE_IPV4_HNAPT, &data, IPPROTO_UDP, 0), 0);
	KUNIT_EXPECT_EQ(test, airoha_ppe_foe_entry_prepare(&t->eth, &hwe, t->wifi,
			PPE_PKT_TYPE_BRIDGE, &data, IPPROTO_UDP, 0), -EOPNOTSUPP);
	data.vlan.num = 1;
	KUNIT_EXPECT_EQ(test, airoha_ppe_foe_entry_prepare(&t->eth, &hwe, t->wifi,
			PPE_PKT_TYPE_IPV4_HNAPT, &data, IPPROTO_UDP, 0), -EOPNOTSUPP);
	data.vlan.num = 0;
	data.pppoe.num = 1;
	KUNIT_EXPECT_EQ(test, airoha_ppe_foe_entry_prepare(&t->eth, &hwe, t->wifi,
			PPE_PKT_TYPE_IPV4_HNAPT, &data, IPPROTO_UDP, 0), -EOPNOTSUPP);

	KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 0, AIROHA_PPE_WCID_ALL), 0);
	KUNIT_EXPECT_FALSE(test, t->eth.ppe->wdma_used);
}

/* A station leaves while it has flows in the hardware and waiting ones, and the
 * servers keep sending. The next station gets its number.
 */
static void ppe_test_wifi_leaves(struct kunit *test)
{
	struct flow_offload *sram, *dram, *waiting, *tv, *guest, *wired, *new;
	u32 before[3][ENTRY_WORDS], gone[2][ENTRY_WORDS];
	struct ppe_test *t = test->priv;
	int i;

	KUNIT_ASSERT_EQ(test, ppe_test_wifi_switch("Y"), 0);
	ppe_test_station(0, mac_phone, 0, 1, 5, 1);
	ppe_test_station(1, mac_tv, 0, 0, 6, 1);
	ppe_test_station(2, mac_guest, 1, 0, 5, 1);	/* same number, other WDMA */

	sram = ppe_test_wifi_flow(test, AF_INET, 5000, mac_phone);
	dram = ppe_test_wifi_flow(test, AF_INET6, 5001, mac_phone);
	waiting = ppe_test_wifi_flow(test, AF_INET, 5002, mac_phone);
	tv = ppe_test_wifi_flow(test, AF_INET, 5003, mac_tv);
	guest = ppe_test_wifi_flow(test, AF_INET, 5004, mac_guest);
	wired = ppe_test_flow(test, AF_INET, 5005);
	ppe_test_add(test, wired);
	ppe_test_rx(test, sram, 1, 5);
	ppe_test_rx(test, dram, 1, 0x7fff);
	ppe_test_rx(test, tv, 1, 6);
	ppe_test_rx(test, guest, 1, DRAM_ENTRIES + 7);
	ppe_test_rx(test, wired, 1, 7);
	KUNIT_ASSERT_EQ(test, ppe_test_sending(t, 0, 5), 2);
	KUNIT_ASSERT_EQ(test, ppe_test_sending(t, 0, 6), 1);
	KUNIT_ASSERT_EQ(test, ppe_test_sending(t, 1, 5), 1);
	KUNIT_ASSERT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 12);
	memcpy(before[0], ppe_test_entry(t, 6), PPE_ENTRY_SIZE);
	memcpy(before[1], ppe_test_entry(t, DRAM_ENTRIES + 7), PPE_ENTRY_SIZE);
	memcpy(before[2], ppe_test_entry(t, 7), PPE_ENTRY_SIZE);
	memcpy(gone[0], ppe_test_entry(t, 5), PPE_ENTRY_SIZE);
	memcpy(gone[1], ppe_test_entry(t, 0x7fff), PPE_ENTRY_SIZE);

	fake_stations[0].there = false;
	KUNIT_EXPECT_EQ(test, airoha_ppe_wdma_flush(0, 5), 0);
	KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 0, 5), 0);
	KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 9);

	/* the others go on */
	KUNIT_EXPECT_MEMEQ(test, ppe_test_entry(t, 6), before[0], PPE_ENTRY_SIZE);
	KUNIT_EXPECT_MEMEQ(test, ppe_test_entry(t, DRAM_ENTRIES + 7), before[1], PPE_ENTRY_SIZE);
	KUNIT_EXPECT_MEMEQ(test, ppe_test_entry(t, 7), before[2], PPE_ENTRY_SIZE);
	ppe_test_guard_says(test, "intact from 0x145000 to 0x27ffff\n");

	/* A PPE that is in the middle of reading an entry must not find another
	 * station in it. The address is gone.
	 */
	KUNIT_EXPECT_EQ(test, ppe_test_entry(t, 5)[1], 0);
	KUNIT_EXPECT_MEMEQ(test, &ppe_test_entry(t, 5)[4], &gone[0][4], PPE_ENTRY_SIZE - 16);
	KUNIT_EXPECT_EQ(test, ppe_test_entry(t, 0x7fff)[1], 0);
	KUNIT_EXPECT_MEMEQ(test, &ppe_test_entry(t, 0x7fff)[4], &gone[1][4], PPE_ENTRY_SIZE - 16);

	/* more packets for the old station, with and without the kernel
	 * offering the flows again
	 */
	for (i = 0; i < 2; i++) {
		ppe_test_rx(test, sram, 1, 5);
		ppe_test_rx(test, dram, 1, 0x7fff);
		ppe_test_rx(test, waiting, 1, 8);
		ppe_test_rx(test, waiting, 1, DRAM_ENTRIES + 8);
		KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 0, 5), 0);
		flow_offload_refresh(&t->table, sram, true);
		flow_offload_refresh(&t->table, dram, true);
		flow_offload_refresh(&t->table, waiting, true);
		nf_flow_table_offload_flush(&t->table);
		KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 9);
	}

	/* a new station has the number now */
	ppe_test_station(3, mac_pc, 0, 1, 5, 1);
	new = ppe_test_wifi_flow(test, AF_INET, 5006, mac_pc);
	ppe_test_rx(test, new, 1, 9);
	ppe_test_rx(test, sram, 1, 5);
	ppe_test_rx(test, dram, 1, 0x7fff);
	ppe_test_rx(test, waiting, 1, 8);
	KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 0, 5), 1);
	KUNIT_EXPECT_EQ(test, ppe_test_entry(t, 9)[12], 0x02bbccdd);

	/* the old one comes back with another number and is offered again */
	ppe_test_station(0, mac_phone, 0, 1, 77, 1);
	flow_offload_refresh(&t->table, sram, true);
	nf_flow_table_offload_flush(&t->table);
	ppe_test_rx(test, sram, 1, 5);
	KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 0, 77), 1);
	KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 0, 5), 1);
	KUNIT_EXPECT_EQ(test, ppe_test_entry(t, 5)[12], 0x02010203);

	/* what the kernel asks for later about flows that are gone */
	ppe_test_poll(t, dram);
	flow_offload_teardown(waiting);
	nf_flow_table_gc_run(&t->table);
	nf_flow_table_offload_flush(&t->table);
	KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 0, AIROHA_PPE_WCID_ALL), 3);
}

/* Entries that the hardware brings back, before, during and after the flush */
static void ppe_test_wifi_late(struct kunit *test)
{
	static const u32 at[] = { 5, DRAM_ENTRIES + 7 };
	struct ppe_test *t = test->priv;
	struct flow_offload *flow;
	u32 *entry;
	int i;

	KUNIT_ASSERT_EQ(test, ppe_test_wifi_switch("Y"), 0);
	ppe_test_station(0, mac_phone, 0, 0, 5, 1);
	for (i = 0; i < ARRAY_SIZE(at); i++) {
		flow = ppe_test_wifi_flow(test, AF_INET, 5000 + i, mac_phone);
		ppe_test_rx(test, flow, 1, at[i]);
		entry = ppe_test_entry(t, at[i]);
		memcpy(fake_late_words, entry, PPE_ENTRY_SIZE);
		fake_late_entry = entry;

		/* the flow ended, but a late packet has bound the entry again:
		 * no flow knows of it
		 */
		flow_offload_teardown(flow);
		nf_flow_table_gc_run(&t->table);
		nf_flow_table_offload_flush(&t->table);
		KUNIT_ASSERT_EQ(test, ppe_test_state(t, at[i]), AIROHA_FOE_STATE_INVALID);
		entry[0] = fake_late_words[0];
		KUNIT_ASSERT_EQ(test, ppe_test_sending(t, 0, 5), 1);
		KUNIT_EXPECT_EQ(test, airoha_ppe_wdma_flush(0, 5), 0);
		KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 0, 5), 0);

		/* only the first word, with the time, while the flush runs */
		fake_late = 1;
		fake_late_size = 4;
		KUNIT_EXPECT_EQ(test, airoha_ppe_wdma_flush(0, 5), 0);
		KUNIT_EXPECT_EQ(test, fake_late, 0);
		KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 0, 5), 0);

		/* the same after it: the entry fits no packet */
		entry[0] = fake_late_words[0];
		KUNIT_EXPECT_EQ(test, entry[1], 0);
		KUNIT_EXPECT_EQ(test, airoha_ppe_wdma_flush(0, 5), 0);

		/* the whole entry, more than once */
		fake_late = 4;
		fake_late_size = PPE_ENTRY_SIZE;
		KUNIT_EXPECT_EQ(test, airoha_ppe_wdma_flush(0, 5), 0);
		KUNIT_EXPECT_EQ(test, fake_late, 0);
		KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 0, 5), 0);
		KUNIT_EXPECT_EQ(test, entry[1], 0);

		/* an ended flow leaves its address in the entry: not after this */
		memcpy(entry, fake_late_words, PPE_ENTRY_SIZE);
		entry[0] &= ~AIROHA_FOE_IB1_BIND_STATE;
		KUNIT_EXPECT_EQ(test, airoha_ppe_wdma_flush(0, 5), 0);
		KUNIT_EXPECT_EQ(test, entry[1], 0);

		/* the PPE has begun to count another flow here, leave it alone */
		memcpy(entry, fake_late_words, PPE_ENTRY_SIZE);
		FIELD_MODIFY(AIROHA_FOE_IB1_BIND_STATE, entry, AIROHA_FOE_STATE_UNBIND);
		KUNIT_EXPECT_EQ(test, airoha_ppe_wdma_flush(0, 5), 0);
		KUNIT_EXPECT_NE(test, entry[1], 0);
	}
}

/* When the chip does not play along: an error, and in bounded time */
static void ppe_test_wifi_flush_fails(struct kunit *test)
{
	struct ppe_test *t = test->priv;
	struct flow_offload *flow;
	unsigned long start;

	KUNIT_ASSERT_EQ(test, ppe_test_wifi_switch("Y"), 0);
	ppe_test_station(0, mac_phone, 0, 0, 5, 1);
	flow = ppe_test_wifi_flow(test, AF_INET, 5000, mac_phone);
	ppe_test_rx(test, flow, 1, 5);
	memcpy(fake_late_words, ppe_test_entry(t, 5), PPE_ENTRY_SIZE);

	/* the entry comes back for ever */
	fake_late = INT_MAX;
	fake_late_size = PPE_ENTRY_SIZE;
	fake_late_entry = ppe_test_entry(t, 5);
	start = jiffies;
	KUNIT_EXPECT_EQ(test, airoha_ppe_wdma_flush(0, 5), -ETIMEDOUT);
	KUNIT_EXPECT_TRUE(test, time_before(jiffies, start + HZ));
	KUNIT_EXPECT_EQ(test, ppe_test_wifi_switch("N"), -ETIMEDOUT);
	KUNIT_EXPECT_FALSE(test, airoha_ppe_wifi_wanted);
	fake_late = 0;
	KUNIT_EXPECT_EQ(test, airoha_ppe_wdma_flush(0, 5), 0);

	/* the PPE is never done */
	KUNIT_ASSERT_EQ(test, ppe_test_wifi_switch("Y"), 0);
	flow_offload_refresh(&t->table, flow, true);
	nf_flow_table_offload_flush(&t->table);
	ppe_test_rx(test, flow, 1, 5);
	KUNIT_ASSERT_EQ(test, ppe_test_sending(t, 0, 5), 1);
	fake_reg[REG_PPE_GLO_CFG(0) / 4] |= PPE_GLO_CFG_BUSY_MASK;
	start = jiffies;
	KUNIT_EXPECT_EQ(test, airoha_ppe_wdma_flush(0, 5), -ETIMEDOUT);
	KUNIT_EXPECT_TRUE(test, time_before(jiffies, start + HZ));
	/* gone all the same */
	KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 0, 5), 0);
	fake_reg[REG_PPE_GLO_CFG(0) / 4] &= ~PPE_GLO_CFG_BUSY_MASK;

	/* the SRAM does not answer, so nobody knows what is in it */
	flow_offload_refresh(&t->table, flow, true);
	nf_flow_table_offload_flush(&t->table);
	ppe_test_rx(test, flow, 1, 5);
	fake_sram_stuck = true;
	fake_reg[REG_PPE_RAM_CTRL(0) / 4] = 0;
	KUNIT_EXPECT_EQ(test, airoha_ppe_wdma_flush(0, 5), -EIO);
	KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 0, 5), 1);
	ppe_test_rx(test, flow, 1, 6);
	fake_sram_stuck = false;
	KUNIT_EXPECT_EQ(test, airoha_ppe_wdma_flush(0, 5), 0);
	KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 0, 5), 0);
	KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 1);
}

/* A whole WDMA, and the switch */
static void ppe_test_wifi_flush_all(struct kunit *test)
{
	struct flow_offload *a, *b, *c, *wired;
	struct ppe_test *t = test->priv;

	KUNIT_ASSERT_EQ(test, ppe_test_wifi_switch("Y"), 0);
	ppe_test_station(0, mac_phone, 0, 0, 0, 0);
	ppe_test_station(1, mac_tv, 0, 1, 255, 63);
	ppe_test_station(2, mac_guest, 1, 1, 0, 0);
	a = ppe_test_wifi_flow(test, AF_INET, 5000, mac_phone);
	b = ppe_test_wifi_flow(test, AF_INET6, 5001, mac_tv);
	c = ppe_test_wifi_flow(test, AF_INET, 5002, mac_guest);
	wired = ppe_test_flow(test, AF_INET, 5003);
	ppe_test_add(test, wired);
	ppe_test_rx(test, a, 1, 5);
	ppe_test_rx(test, b, 1, DRAM_ENTRIES + 5);
	ppe_test_rx(test, c, 1, 6);
	ppe_test_rx(test, wired, 0, 7);
	ppe_test_rx(test, wired, 1, DRAM_ENTRIES + 7);

	KUNIT_EXPECT_EQ(test, airoha_ppe_wdma_flush(0, AIROHA_PPE_WCID_ALL), 0);
	KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 0, AIROHA_PPE_WCID_ALL), 0);
	KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 1, 0), 1);

	flow_offload_refresh(&t->table, a, true);
	nf_flow_table_offload_flush(&t->table);
	ppe_test_rx(test, a, 1, 5);
	KUNIT_ASSERT_EQ(test, ppe_test_sending(t, 0, 0), 1);
	KUNIT_EXPECT_EQ(test, ppe_test_wifi_switch("N"), 0);
	KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 0, AIROHA_PPE_WCID_ALL), 0);
	KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 1, AIROHA_PPE_WCID_ALL), 0);

	/* wired hardware NAT goes on, and WiFi stays out */
	KUNIT_EXPECT_EQ(test, ppe_test_state(t, 7), AIROHA_FOE_STATE_BIND);
	KUNIT_EXPECT_EQ(test, ppe_test_state(t, DRAM_ENTRIES + 7), AIROHA_FOE_STATE_BIND);
	fake_lookups = 0;
	flow_offload_refresh(&t->table, a, true);
	nf_flow_table_offload_flush(&t->table);
	ppe_test_rx(test, a, 1, 5);
	KUNIT_EXPECT_EQ(test, fake_lookups, 0);
	KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 0, AIROHA_PPE_WCID_ALL), 0);
}

/* A flow has just left an entry, and a packet that wants it for another flow is
 * waiting for the lock already
 */
static void ppe_test_wifi_reuse(struct kunit *test)
{
	struct flow_offload *old = ppe_test_flow(test, AF_INET, 5000);
	struct flow_offload *new = ppe_test_flow(test, AF_INET, 5001);
	struct flow_offload *other = ppe_test_flow(test, AF_INET, 5002);
	struct flow_offload *phone;
	struct ppe_test *t = test->priv;
	struct sk_buff *skb = ppe_test_skb(test, new, 0);

	/* no flows to WiFi: at once, as ever */
	ppe_test_add(test, old);
	ppe_test_add(test, new);
	ppe_test_rx(test, old, 0, 5);
	t->eth.ppe->foe_check_time[5] = (u16)jiffies - HZ;
	flow_offload_teardown(old);
	nf_flow_table_gc_run(&t->table);
	nf_flow_table_offload_flush(&t->table);
	airoha_ppe_foe_insert_entry(t->eth.ppe, skb, 5, false);
	KUNIT_EXPECT_EQ(test, ppe_test_state(t, 5), AIROHA_FOE_STATE_BIND);
	kfree_skb(skb);

	/* with them: 0.1 s later, whether a flow by wire has left the entry or
	 * one to a station
	 */
	KUNIT_ASSERT_EQ(test, ppe_test_wifi_switch("Y"), 0);
	ppe_test_station(0, mac_phone, 0, 0, 5, 1);
	phone = ppe_test_wifi_flow(test, AF_INET, 5003, mac_phone);
	ppe_test_rx(test, phone, 1, 6);
	ppe_test_add(test, other);
	skb = ppe_test_skb(test, other, 0);

	t->eth.ppe->foe_check_time[5] = (u16)jiffies - HZ;
	flow_offload_teardown(new);
	nf_flow_table_gc_run(&t->table);
	nf_flow_table_offload_flush(&t->table);
	airoha_ppe_foe_insert_entry(t->eth.ppe, skb, 5, false);
	KUNIT_EXPECT_EQ(test, ppe_test_state(t, 5), AIROHA_FOE_STATE_INVALID);

	t->eth.ppe->foe_check_time[6] = (u16)jiffies - HZ;
	KUNIT_EXPECT_EQ(test, airoha_ppe_wdma_flush(0, 5), 0);
	airoha_ppe_foe_insert_entry(t->eth.ppe, skb, 6, false);
	KUNIT_EXPECT_EQ(test, ppe_test_state(t, 6), AIROHA_FOE_STATE_INVALID);

	msleep(120);
	airoha_ppe_foe_insert_entry(t->eth.ppe, skb, 6, false);
	KUNIT_EXPECT_EQ(test, ppe_test_state(t, 6), AIROHA_FOE_STATE_BIND);
	kfree_skb(skb);
}

static struct sk_buff *meanwhile_skb[2];
static struct airoha_ppe *meanwhile_ppe;

static void ppe_test_packets_meanwhile(void)
{
	/* for the station that leaves, to its old entry and to an empty one */
	airoha_ppe_foe_insert_entry(meanwhile_ppe, meanwhile_skb[0], 5, false);
	airoha_ppe_foe_insert_entry(meanwhile_ppe, meanwhile_skb[0], 10, false);
	/* for one that stays, to the entry that got free and to an empty one */
	airoha_ppe_foe_insert_entry(meanwhile_ppe, meanwhile_skb[1], 5, false);
	KUNIT_EXPECT_NE(kunit_get_current_test(),
			FIELD_GET(AIROHA_FOE_IB1_BIND_STATE, fake_sram[5][0]),
			AIROHA_FOE_STATE_BIND);
	airoha_ppe_foe_insert_entry(meanwhile_ppe, meanwhile_skb[1], 11, false);
}

/* Packets go on coming while the flush runs */
static void ppe_test_wifi_meanwhile(struct kunit *test)
{
	struct flow_offload *phone, *tv;
	struct ppe_test *t = test->priv;

	KUNIT_ASSERT_EQ(test, ppe_test_wifi_switch("Y"), 0);
	ppe_test_station(0, mac_phone, 0, 0, 5, 1);
	ppe_test_station(1, mac_tv, 0, 0, 6, 1);
	phone = ppe_test_wifi_flow(test, AF_INET, 5000, mac_phone);
	tv = ppe_test_wifi_flow(test, AF_INET, 5001, mac_tv);
	ppe_test_rx(test, phone, 1, 5);

	meanwhile_ppe = t->eth.ppe;
	meanwhile_skb[0] = ppe_test_skb(test, phone, 1);
	meanwhile_skb[1] = ppe_test_skb(test, tv, 1);
	memset(t->eth.ppe->foe_check_time, 0, SRAM_ENTRIES * 2);
	msleep(120);
	fake_meanwhile = ppe_test_packets_meanwhile;
	KUNIT_EXPECT_EQ(test, airoha_ppe_wdma_flush(0, 5), 0);
	KUNIT_EXPECT_NULL(test, fake_meanwhile);
	KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 0, 5), 0);
	KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 0, 6), 1);
	KUNIT_EXPECT_EQ(test, ppe_test_state(t, 11), AIROHA_FOE_STATE_BIND);
	kfree_skb(meanwhile_skb[0]);
	kfree_skb(meanwhile_skb[1]);
}

/* The other chips have another port, and the number of the WDMA elsewhere */
static void ppe_test_wifi_en7581(struct kunit *test)
{
	struct airoha_flow_data data = { .eth.h_dest = { 2 } };
	struct ppe_test *t = test->priv;
	struct airoha_foe_entry hwe;

	t->soc.version = en7581;
	ppe_test_station(0, data.eth.h_dest, 1, 0, 0x3ff, 9);
	KUNIT_EXPECT_EQ(test, airoha_ppe_foe_entry_prepare(&t->eth, &hwe, t->wifi,
			PPE_PKT_TYPE_IPV4_HNAPT, &data, IPPROTO_UDP, 0), 0);
	KUNIT_EXPECT_EQ(test, hwe.ipv4.ib2, 0x0003e0e1);
	KUNIT_EXPECT_EQ(test, hwe.ipv4.data, 0x097f0000);
	KUNIT_EXPECT_EQ(test, hwe.ipv4.l2.common.etype, 0x0bff);
	KUNIT_EXPECT_EQ(test, airoha_ppe_wdma_flush(1, 5), -EOPNOTSUPP);
	t->soc.version = en7523;
}
#endif /* HAVE_WIFI */

#include "airoha_ppe_stock_test.c"

static struct kunit_case ppe_test_cases[] = {
	PPE_STOCK_TEST_CASES,
	KUNIT_CASE(ppe_test_off_by_default),
	KUNIT_CASE(ppe_test_keepalive_copies),
	KUNIT_CASE(ppe_test_mac_range),
	KUNIT_CASE(ppe_test_guard),
	KUNIT_CASE(ppe_test_registers),
	KUNIT_CASE(ppe_test_bind_ipv4),
	KUNIT_CASE(ppe_test_bind_ipv6),
	KUNIT_CASE(ppe_test_pppoe_vlan),
	KUNIT_CASE(ppe_test_switch_plain),
	KUNIT_CASE(ppe_test_switch_vlan),
	KUNIT_CASE(ppe_test_switch_pppoe),
	KUNIT_CASE(ppe_test_switch_pppoe_vlan),
	KUNIT_CASE(ppe_test_foreign_entry),
	KUNIT_CASE(ppe_test_last_used),
	KUNIT_CASE(ppe_test_aged),
	KUNIT_CASE(ppe_test_many),
	KUNIT_CASE(ppe_test_wifi),
	KUNIT_CASE(ppe_test_switched_off),
	KUNIT_CASE(ppe_test_reload),
	KUNIT_CASE(ppe_test_reload_port),
	KUNIT_CASE(ppe_test_reload_others),
	KUNIT_CASE(ppe_test_stuck),
	KUNIT_CASE(ppe_test_no_memory),
	KUNIT_CASE(ppe_test_en7581),
#ifdef HAVE_WIFI
	KUNIT_CASE(ppe_test_wifi_ipv4),
	KUNIT_CASE(ppe_test_wifi_ipv6),
	KUNIT_CASE(ppe_test_wifi_off),
	KUNIT_CASE(ppe_test_wifi_wired),
	KUNIT_CASE(ppe_test_wifi_refused),
	KUNIT_CASE(ppe_test_wifi_leaves),
	KUNIT_CASE(ppe_test_wifi_late),
	KUNIT_CASE(ppe_test_wifi_flush_fails),
	KUNIT_CASE(ppe_test_wifi_flush_all),
	KUNIT_CASE(ppe_test_wifi_reuse),
	KUNIT_CASE(ppe_test_wifi_meanwhile),
	KUNIT_CASE(ppe_test_wifi_en7581),
#endif
	{}
};

static struct kunit_suite ppe_test_suite = {
	.name = "airoha_ppe",
	.suite_init = ppe_test_suite_init,
	.init = ppe_test_init,
	.exit = ppe_test_exit,
	.test_cases = ppe_test_cases,
};
kunit_test_suite(ppe_test_suite);

MODULE_DESCRIPTION("Test of the EN7523 hardware NAT on a PC");
MODULE_LICENSE("GPL");
