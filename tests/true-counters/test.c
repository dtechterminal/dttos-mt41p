/* See ../true-counters.sh. Every frame goes over the wire of a switch port and
 * then through the CPU or the hardware. In the end each device above the port
 * shows what went through it, or it is named as not counted.
 */
#include <net/flow_path.h>
#include "flow_path.c"

typedef int32_t s32;
#define ETH_FCS_LEN 4
#define GFP_KERNEL 0
#define kzalloc(n, f) calloc(1, n)
#define LIST_HEAD(n) struct list_head n = { &n, &n }
struct work_struct { int unused; };
#define DECLARE_DELAYED_WORK(n, f) struct work_struct n
#define schedule_delayed_work(w, t) ((void)(w))
#define local_bh_disable()
#define local_bh_enable()
#define rcu_read_lock()
#define rcu_read_unlock()
static struct net init_net;

struct rtnl_link_stats64 { u64 rx_packets, tx_packets, rx_bytes, tx_bytes; };
enum kind { PORT, WLAN, VLAN, BRIDGE, PPP };
static struct net_device *devs[32];
static struct { enum kind kind; bool bridged; struct rtnl_link_stats64 wire, want; } of[32];
static u32 ndev;
struct net_device *dev_get_by_index_rcu(struct net *n, u32 i) { return i < 32 ? devs[i] : NULL; }
static bool dsa_user_dev_check(const struct net_device *d) { return of[d->ifindex].kind == PORT; }
static bool netif_is_bridge_port(const struct net_device *d) { return of[d->ifindex].bridged; }
static bool netif_is_bridge_master(const struct net_device *d) { return of[d->ifindex].kind == BRIDGE; }
static void dev_fetch_sw_netstats(struct rtnl_link_stats64 *s, const struct pcpu_sw_netstats *t)
{ s->rx_packets += t->rx_packets; s->rx_bytes += t->rx_bytes; s->tx_packets += t->tx_packets; s->tx_bytes += t->tx_bytes; }
static void (*meanwhile)(void);	/* between the two readings of the CPU's counters */
static void dev_get_stats(struct net_device *d, struct rtnl_link_stats64 *s)
{
	if (meanwhile) meanwhile();
	*s = of[d->ifindex].wire;
	/* the packet counters of the switch have 32 bits */
	s->rx_packets = (u32)s->rx_packets; s->tx_packets = (u32)s->tx_packets;
}
#include "airoha_ppe_acct.h"

static struct net_device *dev(const char *name, enum kind k, struct net_device *down)
{
	struct net_device *d = calloc(1, sizeof(*d));

	d->name = name; d->ifindex = ++ndev; d->down = down; devs[ndev] = d; of[ndev].kind = k;
	d->type = k == PPP ? ARPHRD_PPP : ARPHRD_ETHER;
	d->vlan = k == VLAN;
	d->vlan_pcpu_stats = calloc(1, sizeof(*d->vlan_pcpu_stats));
	d->tstats = calloc(1, sizeof(*d->tstats));
	if (k != VLAN) d->pcpu_stat_type = NETDEV_PCPU_STAT_TSTATS;
	return d;
}
static bool upper(const struct net_device *d) { return d->down; }
static struct net_device *port(struct net_device *d) { while (upper(d)) d = d->down; return d; }
static struct flow_path walk(struct net_device *d)
{
	struct flow_path p = {};
	bool out = false;

	for (; upper(d); d = d->down) {
		enum kind k = of[d->ifindex].kind;

		flow_path_push(&p, k == BRIDGE ? DEV_PATH_BRIDGE : k == PPP ? DEV_PATH_PPPOE : DEV_PATH_VLAN, d, k == BRIDGE && !out);
		out |= k != BRIDGE;
	}
	return p;
}

/* one frame with @ip bytes of IP over the wire of @top's port; @cpu: the
 * kernel has it, and each device counts it
 */
static void frame(struct net_device *top, unsigned int ip, bool tx, bool cpu)
{
	struct net_device *d, *p = port(top);
	unsigned int l2 = 0, len;

	for (d = top; upper(d); d = d->down) {
		enum kind k = of[d->ifindex].kind;
		struct rtnl_link_stats64 *w = &of[d->ifindex].want;

		len = ip + l2 + (tx && k != PPP ? ETH_HLEN : 0);
		if (tx) { w->tx_packets++; w->tx_bytes += len; } else { w->rx_packets++; w->rx_bytes += len; }
		if (cpu) flow_path_dev_add(&init_net, d->ifindex, tx, 1, len);
		l2 += k == PPP ? PPPOE_SES_HLEN : k == VLAN ? VLAN_HLEN : 0;
	}
	len = ip + l2 + ETH_HLEN;
	if (tx) { of[p->ifindex].wire.tx_packets++; of[p->ifindex].wire.tx_bytes += len + ETH_FCS_LEN; }
	else { of[p->ifindex].wire.rx_packets++; of[p->ifindex].wire.rx_bytes += len + ETH_FCS_LEN; }
	if (cpu) flow_path_dev_add(&init_net, p->ifindex, tx, 1, len);
}

struct way { struct net_device *in, *out; struct airoha_acct_chain *ci, *co; };
static void cpu(struct way *w, unsigned int ip) { frame(w->in, ip, false, true); frame(w->out, ip, true, true); }
static void chip(struct way *w, unsigned int ip) { frame(w->in, ip, false, false); frame(w->out, ip, true, false); }
static struct airoha_acct_chain *get(struct net_device *top)
{ struct flow_path p = walk(top); return airoha_acct_get(port(top)->ifindex, &p); }
static void bind(struct way *w) { w->ci = get(w->in); w->co = get(w->out); }
static void unbind(struct way *w) { airoha_acct_put(w->ci); airoha_acct_put(w->co); w->ci = w->co = NULL; }
static void tick(void) { jiffies += AIROHA_ACCT_INTERVAL; airoha_acct_round(); }

static int bad, good;
static void ok(bool v, const char *what) { printf("%s %s\n", v ? "PASS" : "FAIL", what); if (v) good++; else bad++; }
static bool is_true(struct net_device *d)
{
	struct rtnl_link_stats64 s = {}, *w = &of[d->ifindex].want;

	if (d->vlan) { struct vlan_pcpu_stats *v = d->vlan_pcpu_stats; s = (struct rtnl_link_stats64){ v->rx_packets, v->tx_packets, v->rx_bytes, v->tx_bytes }; }
	else dev_fetch_sw_netstats(&s, d->tstats);
	if (!memcmp(&s, w, sizeof(s)))
		return true;
	printf("     %s: rx %llu of %llu, tx %llu of %llu\n", d->name, (unsigned long long)s.rx_bytes, (unsigned long long)w->rx_bytes,
	       (unsigned long long)s.tx_bytes, (unsigned long long)w->tx_bytes);
	return false;
}
static bool named(struct net_device *d)	/* in the parameter "uncounted" */
{
	struct airoha_acct_chain *c;
	struct airoha_acct_port *p;
	unsigned int i;

	list_for_each_entry(p, &airoha_acct_ports, node)
		list_for_each_entry(c, &p->chains, node)
			for (i = 0; airoha_acct_missed(c) && i < c->path.num; i++)
				if (c->path.dev[i].ifindex == d->ifindex) return true;
	return false;
}
static unsigned int rnd(unsigned int n) { static u32 x = 1; x = x * 69069 + 1; return (x >> 16) % n; }

static void household(struct net_device *wan, struct net_device *lan, struct net_device *wifi, int n)
{
	struct way *d = calloc(n, sizeof(*d)), *u = calloc(n, sizeof(*u)), wd = { wan, wifi }, wu = { wifi, wan };
	int i, k;

	for (i = 0; i < n; i++) {
		d[i] = (struct way){ wan, lan }; u[i] = (struct way){ lan, wan };
		cpu(&u[i], 60); cpu(&d[i], 60);
		bind(&d[i]); bind(&u[i]);
	}
	for (k = 0; k < 20000; k++) {
		i = rnd(n);
		chip(&d[i], 1500 - rnd(900));
		if (k % 2) chip(&u[i], 52 + rnd(200));
		cpu(&wd, 1500); if (k % 2) cpu(&wu, 60);
		if (k % 500 == 0) tick();
		if (k % 701 == 0) { unbind(&d[i]); cpu(&d[i], 1400); bind(&d[i]); }
	}
	for (i = 0; i < n; i++) { chip(&d[i], 1000); unbind(&d[i]); unbind(&u[i]); cpu(&d[i], 700); }
	tick();
	free(d); free(u);
}

static struct net_device *late_dev;
static void late(void)	/* the CPU takes a frame that the switch has counted before */
{ flow_path_dev_add(&init_net, late_dev->ifindex, false, 1, 1518); flow_path_dev_add(&init_net, port(late_dev)->ifindex, false, 1, 1518); meanwhile = NULL; }

int main(void)
{
	struct net_device *lan1 = dev("lan1", PORT, NULL), *lan2 = dev("lan2", PORT, NULL), *lan3 = dev("lan3", PORT, NULL), *wl = dev("phy0-ap0", WLAN, NULL);
	struct net_device *br = dev("br-lan", BRIDGE, lan2), *brw = dev("br-lan", BRIDGE, wl), *line, *voip, *ppp, *v3;
	struct way a, b;

	of[lan2->ifindex].bridged = true;
	line = dev("lan1.3501", VLAN, lan1);
	/* close to the end of 32 bits */
	of[lan1->ifindex].wire = (struct rtnl_link_stats64){ 0xfffffff0u, 0xffffff00u, 0xfffff000u, 0xffffff00u };
	household(line, br, brw, 8);
	ok(of[line->ifindex].want.rx_bytes > 40000000 && is_true(line), "VLAN 3501 on the internet socket, LAN and WiFi, both directions, across the end of 32 bits");
	ok(!named(line), "and it is not named");
	ok(named(br), "the LAN's bridge is: the switch forwards between its ports");

	ppp = dev("pppoe-wan", PPP, dev("lan3.7", VLAN, lan3));
	household(ppp, br, brw, 300);
	ok(is_true(ppp) && is_true(ppp->down) && !named(ppp), "PPPoE in a VLAN, 600 flows");

	/* a second VLAN on the same socket, used by the hardware at the same time */
	voip = dev("lan1.3502", VLAN, lan1);
	a = (struct way){ line, br }; b = (struct way){ voip, br };
	bind(&a); chip(&a, 1500); cpu(&b, 200); tick();
	ok(is_true(line) && is_true(voip) && !named(line), "another VLAN that only the CPU uses does no harm");
	chip(&a, 1400); bind(&b);
	ok(is_true(line), "what went before the second one's first flow is the first one's");
	chip(&b, 1000); unbind(&b);
	ok(named(line) && named(voip), "two VLANs in the hardware: both are named, also after a moment too short for the timer");
	chip(&a, 900); tick();
	{
		struct rtnl_link_stats64 *w = &of[line->ifindex].want;

		ok(line->vlan_pcpu_stats->rx_bytes == w->rx_bytes && voip->vlan_pcpu_stats->rx_bytes == of[voip->ifindex].want.rx_bytes - 1000, "the frame that nobody can place is given to no one");
	}
	of[voip->ifindex].want.rx_bytes -= 1000; of[voip->ifindex].want.rx_packets--;
	jiffies += 61 * HZ; tick();
	ok(named(line) && named(voip), "a minute later they are still named, for who asks once a minute");
	jiffies += 100 * HZ; tick();
	ok(!named(line) && !named(voip) && is_true(line), "and then no longer");

	/* untagged and tagged at the same time */
	b = (struct way){ lan1, br }; bind(&b); chip(&b, 500); tick();
	ok(named(line), "a VLAN next to flows without one");
	unbind(&b); unbind(&a);
	jiffies += 200 * HZ; tick();

	/* the socket is also a member of a bridge */
	of[lan1->ifindex].bridged = true; bind(&a); tick();
	ok(named(line), "a VLAN on a socket that is in a bridge too");
	unbind(&a); of[lan1->ifindex].bridged = false;
	jiffies += 200 * HZ; tick();
	bind(&a);

	/* frames under way between the switch and the CPU */
	frame(line, 1500, false, false); late_dev = line; meanwhile = late; tick();
	ok(line->vlan_pcpu_stats->rx_packets == of[line->ifindex].want.rx_packets, "a frame on its way to the CPU counts once");
	flow_path_dev_add(&init_net, lan1->ifindex, true, 5, 5 * 1000); tick();	/* given to the switch, not sent yet */
	chip(&(struct way){ br, line }, 986); tick();
	of[lan1->ifindex].wire.tx_packets += 5; of[lan1->ifindex].wire.tx_bytes += 5 * 1004; tick();
	ok(line->vlan_pcpu_stats->tx_packets == of[line->ifindex].want.tx_packets && line->vlan_pcpu_stats->tx_bytes == of[line->ifindex].want.tx_bytes, "nor are those on their way out missing in the end");
	unbind(&a);

	/* nothing bound: what the two counters differ by belongs to nobody */
	of[lan1->ifindex].wire.rx_packets += 10; of[lan1->ifindex].wire.rx_bytes += 5000;
	bind(&a); tick();
	ok(line->vlan_pcpu_stats->rx_packets == of[line->ifindex].want.rx_packets, "frames without a flow are given to no one");
	unbind(&a);

	v3 = dev("phy0-ap0.5", VLAN, wl); b = (struct way){ v3, br }; bind(&b); tick();
	ok(named(v3), "a VLAN that is not on a socket of the switch");
	unbind(&b);
	jiffies += 200 * HZ; tick();
	ok(list_empty(&airoha_acct_ports), "nothing is left in the end");

	printf("%d passed, %d failed\n", good, bad);
	return bad ? 1 : 0;
}
