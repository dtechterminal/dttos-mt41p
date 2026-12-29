// SPDX-License-Identifier: GPL-2.0-only
/*
 * Part of airoha_ppe_test.c: the entries for VLAN tags, PPPoE and IPv6 against
 * those of the stock firmware, which packets may name an entry, and WiFi behind
 * such a WAN.
 */
#include <net/ip.h>
#include "stock_entries.h"

/* Is the entry the one that stock makes? What is left out: the queue, which we
 * choose in another way, and word 8, a note of stock's own.
 */
static void ppe_test_like_stock(struct kunit *test, const u32 *our, int i)
{
	const u32 *stock = stock_entries[i].w;
	const char *name = stock_entries[i].name;
	u32 ib2 = AIROHA_FOE_IB2_DSCP | AIROHA_FOE_IB2_PORT_AG |
		  AIROHA_FOE_IB2_PCP | AIROHA_FOE_IB2_MULTICAST |
		  AIROHA_FOE_IB2_FAST_PATH | AIROHA_FOE_IB2_PSE_PORT;
	int k;

	/* the first word, and the tuple of the packet as it comes in */
	for (k = 0; k < (stock_entries[i].ipv6 ? 10 : 4); k++)
		KUNIT_EXPECT_EQ_MSG(test, our[k], stock[k], "%s, word %d", name, k);

	if (!stock_entries[i].ipv6) {
		KUNIT_EXPECT_EQ_MSG(test, our[4] & ib2, stock[4] & ib2, "%s", name);
		for (k = 5; k < 8; k++)
			KUNIT_EXPECT_EQ_MSG(test, our[k], stock[k], "%s, word %d", name, k);
		for (k = 11; k < 16; k++)
			KUNIT_EXPECT_EQ_MSG(test, our[k], stock[k], "%s, word %d", name, k);
		return;
	}

	/* 80 bytes: three words more in the middle, and the whole source address */
	for (k = 10; k < 13; k++)
		KUNIT_EXPECT_EQ_MSG(test, our[k], 0, "%s, word %d", name, k);
	KUNIT_EXPECT_EQ_MSG(test, our[14] & ib2, stock[11] & ib2, "%s", name);
	for (k = 12; k < 15; k++)
		KUNIT_EXPECT_EQ_MSG(test, our[k + 3], stock[k], "%s, word %d", name, k);
	KUNIT_EXPECT_EQ_MSG(test, our[18], stock_entries[i].smac_hi << 16 |
					   stock_entries[i].smac_lo >> 16, "%s", name);
	KUNIT_EXPECT_EQ_MSG(test, our[19], stock_entries[i].smac_lo << 16 |
					   (stock[15] & 0xffff), "%s", name);
}

static void ppe_test_end(struct ppe_test *t, struct flow_offload *flow)
{
	flow_offload_teardown(flow);
	nf_flow_table_gc_run(&t->table);
	nf_flow_table_offload_flush(&t->table);
}

static void ppe_test_push(struct flow_offload_tuple *back, __be16 proto, u16 id)
{
	back->encap[back->encap_num].id = id;
	back->encap[back->encap_num++].proto = proto;
}

static void ppe_test_stock(struct kunit *test)
{
	struct ppe_test *t = test->priv;
	struct flow_offload *flow;
	int i;

	for (i = 0; i < ARRAY_SIZE(stock_entries); i++) {
		struct flow_offload_tuple *back;

		flow = ppe_test_flow(test, stock_entries[i].ipv6 ? AF_INET6 : AF_INET, 5000);
		back = &flow->tuplehash[1].tuple;
		fake_lan_port.index = stock_entries[i].port;
		ppe_test_to(&flow->tuplehash[0].tuple, fake_lan, mac_isp);
		ppe_test_to(back, fake_lan, mac_pc);
		flow->tuplehash[0].tuple.dscp = 10;
		back->dscp = 10;

		/* the flow table counts from the IP header outwards */
		if (stock_entries[i].sid)
			ppe_test_push(back, htons(ETH_P_PPP_SES), stock_entries[i].sid);
		if (stock_entries[i].vlan[1])
			ppe_test_push(back, htons(ETH_P_8021Q), stock_entries[i].vlan[1]);
		if (stock_entries[i].vlan[0])
			ppe_test_push(back, htons(ETH_P_8021Q), stock_entries[i].vlan[0]);

		ppe_test_add(test, flow);
		ppe_test_rx(test, flow, !stock_entries[i].up, i);
		KUNIT_EXPECT_EQ_MSG(test, ppe_test_state(t, i), AIROHA_FOE_STATE_BIND,
				    "%s", stock_entries[i].name);
		ppe_test_like_stock(test, ppe_test_entry(t, i), i);
		ppe_test_end(t, flow);
	}
	fake_lan_port.index = 3;
}

/* The bytes behind the MAC addresses, up to the IP header of the flow */
#define IP4_TO_ROUTER	/* 6rd: IPv6 in IPv4, protocol 41 */ \
	0x45, 0, 0, 68, 0, 0, 0, 0, 64, 41, 0, 0, 198, 51, 100, 1, 203, 0, 113, 2
#define IP6_TO_ROUTER	/* DS-Lite: IPv4 in IPv6, protocol 4 */ \
	0x60, 0, 0, 0, 0, 28, 4, 64, \
	0x20, 1, 0xd, 0xb8, 0, 9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, \
	0x20, 1, 0xd, 0xb8, 0, 9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2
#define PPPOE(code, proto)	0x88, 0x64, 0x11, code, 0x12, 0x34, 0, 30, 0, proto
#define HDR(...)	.len = sizeof((u8[]){ __VA_ARGS__ }), .hdr = { __VA_ARGS__ }

static const struct ppe_test_frame {
	const char *name;
	u8 family;
	bool wanted;
	u8 len;
	u8 hdr[64];
} ppe_test_frames[] = {
	{ "plain", AF_INET, true, HDR(8, 0) },
	{ "VLAN", AF_INET, true, HDR(0x81, 0, 0, 100, 8, 0) },
	{ "802.1ad", AF_INET, true, HDR(0x88, 0xa8, 0, 100, 8, 0) },
	{ "two VLANs", AF_INET, true, HDR(0x81, 0, 0, 200, 0x81, 0, 0, 100, 8, 0) },
	{ "switch tag", AF_INET, true, HDR(0, 3, 0, 0, 8, 0) },
	{ "switch tag with a VLAN", AF_INET, true, HDR(1, 3, 0, 100, 8, 0) },
	{ "switch tag with a VLAN, one more", AF_INET, true,
	  HDR(1, 3, 0, 200, 0x81, 0, 0, 100, 8, 0) },
	{ "PPPoE", AF_INET, true, HDR(PPPOE(0, 0x21)) },
	{ "VLAN and PPPoE", AF_INET, true, HDR(0x81, 0, 0, 100, PPPOE(0, 0x21)) },
	{ "switch tag, VLAN and PPPoE", AF_INET, true, HDR(1, 3, 0, 100, PPPOE(0, 0x21)) },
	{ "plain", AF_INET6, true, HDR(0x86, 0xdd) },
	{ "VLAN", AF_INET6, true, HDR(0x81, 0, 0, 100, 0x86, 0xdd) },
	{ "PPPoE", AF_INET6, true, HDR(PPPOE(0, 0x57)) },
	{ "VLAN and PPPoE", AF_INET6, true, HDR(0x81, 0, 0, 100, PPPOE(0, 0x57)) },
	/* the PPE does not see these flows */
	{ "three VLANs", AF_INET, false,
	  HDR(0x81, 0, 0, 1, 0x81, 0, 0, 2, 0x81, 0, 0, 3, 8, 0) },
	{ "PPPoE discovery", AF_INET, false, HDR(PPPOE(0xa7, 0x21)) },
	{ "PPPoE with the wrong protocol", AF_INET, false, HDR(PPPOE(0, 0x57)) },
	{ "wrong type", AF_INET, false, HDR(0x86, 0xdd) },
	{ "other type", AF_INET, false, HDR(0x88, 0xb5) },
	{ "DS-Lite", AF_INET, false, HDR(0x86, 0xdd, IP6_TO_ROUTER) },
	{ "6rd", AF_INET6, false, HDR(8, 0, IP4_TO_ROUTER) },
	{ "6rd in PPPoE", AF_INET6, false, HDR(PPPOE(0, 0x21), IP4_TO_ROUTER) },
};

/* What can be wrong with the IP header itself */
enum ppe_test_ip {
	GOOD,
	FIRST_FRAGMENT,
	LAST_FRAGMENT,
	WITH_OPTIONS,		/* IPv6: a hop-by-hop header */
	FRAGMENT_HEADER,	/* IPv6 only */
	TOO_SHORT,
};

static void ppe_test_frame(struct kunit *test, struct flow_offload *flow, int dir, u32 hw_idx,
			   const u8 *hdr, u8 len, enum ppe_test_ip ip)
{
	struct flow_offload_tuple *tuple = &flow->tuplehash[dir].tuple;
	struct ppe_test *t = test->priv;
	u8 more = ip == FRAGMENT_HEADER || (ip == WITH_OPTIONS && tuple->l3proto == AF_INET6) ?
		  8 : ip == WITH_OPTIONS ? 4 : 0;
	struct sk_buff *skb = alloc_skb(256, GFP_KERNEL);
	struct udphdr *uh;

	KUNIT_ASSERT_NOT_NULL(test, skb);
	skb_reset_mac_header(skb);
	skb_put_zero(skb, 2 * ETH_ALEN);
	skb_put_data(skb, hdr, len);

	if (tuple->l3proto == AF_INET) {
		struct iphdr *iph = skb_put_zero(skb, sizeof(*iph) + more);

		iph->version = 4;
		iph->ihl = 5 + more / 4;
		iph->protocol = IPPROTO_UDP;
		iph->tot_len = htons(sizeof(*iph) + more + sizeof(*uh));
		iph->saddr = tuple->src_v4.s_addr;
		iph->daddr = tuple->dst_v4.s_addr;
		if (ip == FIRST_FRAGMENT)
			iph->frag_off = htons(IP_MF);
		if (ip == LAST_FRAGMENT)
			iph->frag_off = htons(185);
	} else {
		struct ipv6hdr *ip6h = skb_put_zero(skb, sizeof(*ip6h));

		ip6h->version = 6;
		ip6h->nexthdr = !more ? IPPROTO_UDP :
				ip == WITH_OPTIONS ? NEXTHDR_HOP : NEXTHDR_FRAGMENT;
		ip6h->payload_len = htons(more + sizeof(*uh));
		ip6h->saddr = tuple->src_v6;
		ip6h->daddr = tuple->dst_v6;
		if (more)
			*(u8 *)skb_put_zero(skb, more) = IPPROTO_UDP;
	}

	uh = skb_put_zero(skb, sizeof(*uh));
	uh->source = tuple->src_port;
	uh->dest = tuple->dst_port;
	if (ip == TOO_SHORT)
		skb_trim(skb, skb->len - 6);
	/* as after eth_type_trans() */
	skb_pull(skb, ETH_HLEN);

	t->eth.ppe->foe_check_time[hw_idx] = (u16)jiffies - HZ;
	airoha_ppe_check_skb(&t->eth.ppe->dev, skb, hw_idx, false);
	kfree_skb(skb);
}

static void ppe_test_which_packets(struct kunit *test)
{
	static const u8 ip4[] = { 8, 0 }, ip6[] = { 0x86, 0xdd };
	struct ppe_test *t = test->priv;
	struct flow_offload *flow;
	int i;

	for (i = 0; i < ARRAY_SIZE(ppe_test_frames); i++) {
		const struct ppe_test_frame *f = &ppe_test_frames[i];

		flow = ppe_test_flow(test, f->family, 5000);
		ppe_test_add(test, flow);
		ppe_test_frame(test, flow, 0, i, f->hdr, f->len, GOOD);
		KUNIT_EXPECT_EQ_MSG(test, ppe_test_state(t, i) == AIROHA_FOE_STATE_BIND,
				    f->wanted, "%s, IPv%d", f->name,
				    f->family == AF_INET ? 4 : 6);
		ppe_test_end(t, flow);
	}

	for (i = GOOD; i <= TOO_SHORT; i++) {
		if (i != FRAGMENT_HEADER) {
			flow = ppe_test_flow(test, AF_INET, 5000);
			ppe_test_add(test, flow);
			ppe_test_frame(test, flow, 0, 100 + i, ip4, 2, i);
			KUNIT_EXPECT_EQ_MSG(test, ppe_test_state(t, 100 + i) == AIROHA_FOE_STATE_BIND,
					    i == GOOD, "IPv4, %d", i);
			ppe_test_end(t, flow);
		}
		if (i != FIRST_FRAGMENT && i != LAST_FRAGMENT) {
			flow = ppe_test_flow(test, AF_INET6, 5000);
			ppe_test_add(test, flow);
			ppe_test_frame(test, flow, 0, 110 + i, ip6, 2, i);
			KUNIT_EXPECT_EQ_MSG(test, ppe_test_state(t, 110 + i) == AIROHA_FOE_STATE_BIND,
					    i == GOOD, "IPv6, %d", i);
			ppe_test_end(t, flow);
		}
	}
}

/* DS-Lite, 6rd, WireGuard: neither way is for the PPE */
static void ppe_test_tunnel(struct kunit *test)
{
	struct flow_offload *flow = ppe_test_flow(test, AF_INET, 5000);
	struct ppe_test *t = test->priv;

	t->wifi->type = ARPHRD_TUNNEL6;
	ppe_test_to(&flow->tuplehash[0].tuple, t->wifi, mac_isp);
	eth_zero_addr(flow->tuplehash[0].tuple.out.h_dest);
	flow->tuplehash[1].tuple.iifidx = t->wifi->ifindex;
	ppe_test_add(test, flow);
	KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 0);
	KUNIT_EXPECT_TRUE(test, hlist_empty(&t->eth.ppe->pending_flows));
	t->wifi->type = ARPHRD_ETHER;
}

/* UDP into PPPoE can be too long, TCP can not. What comes back always fits. */
static void ppe_test_pppoe_udp(struct kunit *test)
{
	struct ppe_test *t = test->priv;
	struct flow_offload *flow;
	int i;

	for (i = 0; i < 8; i++) {
		bool tcp = i & 1, ipv6 = i & 2, wanted = i & 4;

		airoha_ppe_pppoe_udp = wanted;
		flow = ppe_test_flow(test, ipv6 ? AF_INET6 : AF_INET, 5000);
		ppe_test_push(&flow->tuplehash[1].tuple, htons(ETH_P_PPP_SES), 0x1234);
		if (tcp) {
			flow->tuplehash[0].tuple.l4proto = IPPROTO_TCP;
			flow->tuplehash[1].tuple.l4proto = IPPROTO_TCP;
		}
		ppe_test_add(test, flow);
		KUNIT_EXPECT_EQ_MSG(test, atomic_read(&t->eth.flow_table.nelems),
				    tcp || wanted ? 2 : 1, "%d", i);
		/* the way back is found with UDP packets only here */
		if (!tcp) {
			ppe_test_rx(test, flow, 1, i);
			KUNIT_EXPECT_EQ(test, ppe_test_state(t, i), AIROHA_FOE_STATE_BIND);
		}
		ppe_test_end(t, flow);
	}
}

/* The file "mtu" */
static void ppe_test_mtu(struct kunit *test)
{
	struct ppe_test *t = test->priv;
	struct seq_file m = { .size = 120, .private = t->eth.ppe };

	m.buf = kunit_kzalloc(test, m.size, GFP_KERNEL);
	KUNIT_ASSERT_NOT_NULL(test, m.buf);
	ppe_test_add(test, ppe_test_flow(test, AF_INET, 5000));
	/* PPE_MTU_DRP, right in front of the limits: shown and never written */
	KUNIT_EXPECT_EQ(test, EN7523_PPE_MTU_DROP, REG_PPE_MTU(0, 0) - 4);
	KUNIT_EXPECT_EQ(test, fake_reg[EN7523_PPE_MTU_DROP / 4], 0);
	fake_reg[EN7523_PPE_MTU_DROP / 4] = 0x12345678;

	airoha_ppe_debugfs_mtu_show(&m, NULL);
	KUNIT_EXPECT_STREQ(test, m.buf, "0 2000\n1 1534\n2 2008\n3 2012\n4 2016\n5 2020\n6 2024\n"
			   "drop 0x12345678\n");

	KUNIT_EXPECT_EQ(test, airoha_ppe_debugfs_mtu_set(t->eth.ppe, "1 1518\n"), 0);
	KUNIT_EXPECT_EQ(test, airoha_ppe_debugfs_mtu_set(t->eth.ppe, "2 1522"), 0);
	KUNIT_EXPECT_EQ(test, airoha_ppe_debugfs_mtu_set(t->eth.ppe, "7 1518"), -EINVAL);
	KUNIT_EXPECT_EQ(test, airoha_ppe_debugfs_mtu_set(t->eth.ppe, "1 9000"), -EINVAL);
	KUNIT_EXPECT_EQ(test, airoha_ppe_debugfs_mtu_set(t->eth.ppe, "1 60"), -EINVAL);
	KUNIT_EXPECT_EQ(test, airoha_ppe_debugfs_mtu_set(t->eth.ppe, "1518"), -EINVAL);
	KUNIT_EXPECT_EQ(test, airoha_ppe_debugfs_mtu_set(t->eth.ppe, "drop 0x12345678"), -EINVAL);
	m.count = 0;
	airoha_ppe_debugfs_mtu_show(&m, NULL);
	KUNIT_EXPECT_STREQ(test, m.buf, "0 2000\n1 1518\n2 1522\n3 2012\n4 2016\n5 2020\n6 2024\n"
			   "drop 0x12345678\n");
}

/* What the file "bind" says about an entry with everything */
static void ppe_test_bind_file(struct kunit *test)
{
	struct ppe_test *t = test->priv;
	struct seq_file m = { .size = 2000, .private = t->eth.ppe };
	int i;

	m.buf = kunit_kzalloc(test, m.size, GFP_KERNEL);
	KUNIT_ASSERT_NOT_NULL(test, m.buf);

	for (i = 0; i < 2; i++) {
		struct flow_offload *flow = ppe_test_flow(test, i ? AF_INET6 : AF_INET, 5000);

		ppe_test_push(&flow->tuplehash[1].tuple, htons(ETH_P_PPP_SES), 4660);
		ppe_test_push(&flow->tuplehash[1].tuple, htons(ETH_P_8021Q), 100);
		ppe_test_add(test, flow);
		ppe_test_rx(test, flow, 0, 5);
		m.count = 0;
		memset(m.buf, 0, m.size);
		airoha_ppe_debugfs_foe_bind_show(&m, NULL);
		KUNIT_EXPECT_NOT_NULL_MSG(test, strstr(m.buf, i ? "IPv6 5T" : "IPv4 5T"), "%s", m.buf);
		KUNIT_EXPECT_NOT_NULL_MSG(test, strstr(m.buf, " vlan=100,0 pppoe=4660 "), "%s", m.buf);
		KUNIT_EXPECT_NOT_NULL_MSG(test, strstr(m.buf, "eth=02:11:22:33:44:55->02:66:77:88:99:aa"),
					  "%s", m.buf);
		ppe_test_end(t, flow);
	}
}

#ifdef HAVE_WIFI
/* A WiFi station behind every kind of WAN, all through a socket of the switch. The
 * download goes to the station: none of the tags of the cable may be in its entry,
 * nor the tag for the switch. The upload goes by wire, so its entry has to be the one
 * of a computer at a socket. (Up to now the packets of an upload come from the CPU, and
 * the PPE never asks for that entry.)
 */
static void ppe_test_wifi_behind_wan(struct kunit *test)
{
	static const struct {
		const char *name;
		u16 sid, vlan[2];	/* the outer tag first */
		u8 len[2], hdr[2][20];	/* in front of IPv4 and IPv6 */
	} wan[] = {
		{ "plain", 0, { 0, 0 }, { 2, 2 }, { { 8, 0 }, { 0x86, 0xdd } } },
		{ "VLAN", 0, { 100, 0 }, { 6, 6 },
		  { { 0x81, 0, 0, 100, 8, 0 }, { 0x81, 0, 0, 100, 0x86, 0xdd } } },
		{ "two VLANs", 0, { 200, 100 }, { 10, 10 },
		  { { 0x81, 0, 0, 200, 0x81, 0, 0, 100, 8, 0 },
		    { 0x81, 0, 0, 200, 0x81, 0, 0, 100, 0x86, 0xdd } } },
		{ "PPPoE", 0x1234, { 0, 0 }, { 10, 10 },
		  { { PPPOE(0, 0x21) }, { PPPOE(0, 0x57) } } },
		{ "VLAN and PPPoE", 0x1234, { 100, 0 }, { 14, 14 },
		  { { 0x81, 0, 0, 100, PPPOE(0, 0x21) }, { 0x81, 0, 0, 100, PPPOE(0, 0x57) } } },
	};
	static const u32 want[2][ENTRY_WORDS] = { {
		0x61000064, 0xc6336407, 0xcb007102, 0x01bb1770,
		0x00000261, 0xc6336407, 0xc0a8010a, 0x01bb1388,
		0x00000000, 0x00000000, 0x007f3800, 0x04450000,
		0x02010203, 0x04050000, 0x02112233, 0x44550000,
	}, {
		0x6b000064, 0x20010db8, 0x00000002, 0x00000000,
		0x00000020, 0x20010db8, 0x00000001, 0x00000000,
		0x00000010, 0x01bb1388, 0x00000000, 0x00000000,
		0x00000000, 0x007f3800, 0x00000261, 0x04450000,
		0x02010203, 0x04050000, 0x02112233, 0x44550000,
	} };
	struct ppe_test *t = test->priv;
	struct flow_offload_tuple *back;
	struct flow_offload *flow;
	u32 upload[ENTRY_WORDS];
	int i, v6, wifi, udp;

	KUNIT_ASSERT_EQ(test, ppe_test_wifi_switch("Y"), 0);
	ppe_test_station(0, mac_phone, 0, 1, 17, 5);
	fake_reg[REG_FE_FOE_TS / 4] = 100;

	for (i = 0; i < 2 * ARRAY_SIZE(wan); i++) {
		const char *name = wan[i / 2].name;

		v6 = i % 2;
		/* the same upload from a computer at a socket, then from the phone */
		for (wifi = 0; wifi < 2; wifi++) {
			flow = ppe_test_flow(test, v6 ? AF_INET6 : AF_INET, 5000);
			back = &flow->tuplehash[1].tuple;
			ppe_test_to(&flow->tuplehash[0].tuple, fake_lan, mac_isp);
			ppe_test_to(back, wifi ? t->wifi : fake_lan, wifi ? mac_phone : mac_pc);
			if (wan[i / 2].sid)
				ppe_test_push(back, htons(ETH_P_PPP_SES), wan[i / 2].sid);
			if (wan[i / 2].vlan[1])
				ppe_test_push(back, htons(ETH_P_8021Q), wan[i / 2].vlan[1]);
			if (wan[i / 2].vlan[0])
				ppe_test_push(back, htons(ETH_P_8021Q), wan[i / 2].vlan[0]);
			ppe_test_add(test, flow);

			/* down, as the packet comes from that WAN */
			ppe_test_frame(test, flow, 1, 20 + i, wan[i / 2].hdr[v6],
				       wan[i / 2].len[v6], GOOD);
			KUNIT_EXPECT_EQ_MSG(test, ppe_test_state(t, 20 + i), AIROHA_FOE_STATE_BIND,
					    "%s, IPv%d", name, v6 ? 6 : 4);
			KUNIT_EXPECT_EQ_MSG(test, ppe_test_sending(t, 0, 17), wifi, "%s", name);
			if (wifi)
				KUNIT_EXPECT_MEMEQ_MSG(test, ppe_test_entry(t, 20 + i), want[v6],
						       PPE_ENTRY_SIZE, "%s, IPv%d", name,
						       v6 ? 6 : 4);

			/* up */
			ppe_test_rx(test, flow, 0, DRAM_ENTRIES + 2 * i + wifi);
			KUNIT_EXPECT_EQ_MSG(test, ppe_test_state(t, DRAM_ENTRIES + 2 * i + wifi),
					    AIROHA_FOE_STATE_BIND, "%s", name);
			if (!wifi)
				memcpy(upload, ppe_test_entry(t, DRAM_ENTRIES + 2 * i),
				       PPE_ENTRY_SIZE);
			else
				KUNIT_EXPECT_MEMEQ_MSG(test,
						       ppe_test_entry(t, DRAM_ENTRIES + 2 * i + 1),
						       upload, PPE_ENTRY_SIZE, "%s, IPv%d", name,
						       v6 ? 6 : 4);
			ppe_test_end(t, flow);
		}
	}

	/* UDP into PPPoE is too long from a phone as well. The download stays. */
	for (udp = 0; udp < 2; udp++) {
		airoha_ppe_pppoe_udp = udp;
		flow = ppe_test_flow(test, AF_INET, 5000);
		ppe_test_to(&flow->tuplehash[1].tuple, t->wifi, mac_phone);
		ppe_test_push(&flow->tuplehash[1].tuple, htons(ETH_P_PPP_SES), 0x1234);
		ppe_test_add(test, flow);
		KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 1 + udp);
		ppe_test_rx(test, flow, 1, 50 + udp);
		KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 0, 17), 1);
		ppe_test_end(t, flow);
	}

	/* a tag towards the station: only the upload is for the PPE */
	flow = ppe_test_flow(test, AF_INET, 5000);
	ppe_test_to(&flow->tuplehash[1].tuple, t->wifi, mac_phone);
	ppe_test_push(&flow->tuplehash[0].tuple, htons(ETH_P_8021Q), 100);
	ppe_test_add(test, flow);
	KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 1);
	ppe_test_rx(test, flow, 1, 60);
	KUNIT_EXPECT_EQ(test, ppe_test_sending(t, 0, AIROHA_PPE_WCID_ALL), 0);
	ppe_test_end(t, flow);

	/* a download out of a tunnel: nobody asks for the station */
	flow = ppe_test_flow(test, AF_INET, 5000);
	ppe_test_to(&flow->tuplehash[1].tuple, t->wifi, mac_phone);
	fake_gdm->type = ARPHRD_TUNNEL6;
	fake_lookups = 0;
	ppe_test_add(test, flow);
	KUNIT_EXPECT_EQ(test, fake_lookups, 0);
	KUNIT_EXPECT_EQ(test, atomic_read(&t->eth.flow_table.nelems), 0);
	fake_gdm->type = ARPHRD_ETHER;
}
#define PPE_WIFI_WAN_TEST_CASE	KUNIT_CASE(ppe_test_wifi_behind_wan),
#else
#define PPE_WIFI_WAN_TEST_CASE
#endif

#define PPE_STOCK_TEST_CASES \
	PPE_WIFI_WAN_TEST_CASE \
	KUNIT_CASE(ppe_test_stock), \
	KUNIT_CASE(ppe_test_which_packets), \
	KUNIT_CASE(ppe_test_tunnel), \
	KUNIT_CASE(ppe_test_pppoe_udp), \
	KUNIT_CASE(ppe_test_mtu), \
	KUNIT_CASE(ppe_test_bind_file)
