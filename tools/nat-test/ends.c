// SPDX-License-Identifier: GPL-2.0-only
/*
 * Both ends of a connection through the router, for tools/nat-test.sh: a small
 * provider (static addresses or a PPPoE server, with or without VLAN tags) and a
 * computer in the LAN. Both exist only in this program. It writes and reads
 * Ethernet frames on one or two network sockets of the PC it runs on, whose own
 * addresses, routes and settings are not touched. Every frame that comes back is
 * checked: tags, PPPoE session, addresses, TTL, lengths, checksums, contents.
 *
 * Linux and macOS. Only the opening of the network sockets needs root:
 *
 *   cc -O2 -Wall -Wextra -o ends ends.c
 *   sudo ./ends serve <control file> <LAN socket> [<WAN socket>]
 *   ./ends do <control file> run pc4=... lan4=... [...]      see run()
 *   ./ends do <control file> pppoe                           wait for the session
 *   ./ends do <control file> hello | quit
 */
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <net/if.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;

#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define FRAME_MAX 2048

/* The made-up addresses all start with this, so that one filter finds them */
#define MAC_PREFIX 0x02005e10

struct port {
	int fd;
	char name[IFNAMSIZ];
#ifdef __APPLE__
	u8 *buf;
	unsigned int buf_len;
#endif
};

static void input(struct port *port, const u8 *f, int len);
static void die(const char *fmt, ...) __attribute__((noreturn, format(printf, 1, 2)));

static void die(const char *fmt, ...)
{
	va_list ap;

	va_start(ap, fmt);
	vfprintf(stderr, fmt, ap);
	va_end(ap);
	fputc('\n', stderr);
	exit(1);
}

/* ---- the network sockets of this PC ------------------------------------- */

#ifdef __APPLE__
#include <net/bpf.h>
typedef struct bpf_insn insn;
#else
#include <linux/filter.h>
#include <linux/if_ether.h>
#include <linux/if_packet.h>
typedef struct sock_filter insn;
#endif

/* only frames for our two addresses, and broadcast and multicast */
static insn filter[] = {
	BPF_STMT(BPF_LD | BPF_W | BPF_ABS, 0),
	BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, MAC_PREFIX, 2, 0),
	BPF_STMT(BPF_LD | BPF_B | BPF_ABS, 0),
	BPF_JUMP(BPF_JMP | BPF_JSET | BPF_K, 1, 0, 1),
	BPF_STMT(BPF_RET | BPF_K, 0x40000),
	BPF_STMT(BPF_RET | BPF_K, 0),
};

#ifdef __APPLE__
static void port_open(struct port *p, const char *name)
{
	struct bpf_program prog = { ARRAY_SIZE(filter), filter };
	unsigned int on = 1, off = 0, len = 512 * 1024;
	struct ifreq ifr = {};
	char dev[16];
	int i;

	for (i = 0; i < 256; i++) {
		snprintf(dev, sizeof(dev), "/dev/bpf%d", i);
		p->fd = open(dev, O_RDWR | O_NONBLOCK);
		if (p->fd >= 0 || errno != EBUSY)
			break;
	}
	if (p->fd < 0)
		die("%s: %s", dev, strerror(errno));

	snprintf(p->name, sizeof(p->name), "%s", name);
	snprintf(ifr.ifr_name, sizeof(ifr.ifr_name), "%s", name);
	/* the length has to be set before the interface */
	if (ioctl(p->fd, BIOCSBLEN, &len) || ioctl(p->fd, BIOCSETIF, &ifr) ||
	    ioctl(p->fd, BIOCGBLEN, &p->buf_len) || ioctl(p->fd, BIOCSETF, &prog) ||
	    ioctl(p->fd, BIOCSHDRCMPLT, &on) || ioctl(p->fd, BIOCSSEESENT, &off) ||
	    ioctl(p->fd, BIOCIMMEDIATE, &on) || ioctl(p->fd, BIOCPROMISC, NULL) ||
	    ioctl(p->fd, BIOCFLUSH, NULL))
		die("%s: %s", name, strerror(errno));

	p->buf = malloc(p->buf_len);
	if (!p->buf)
		die("no memory");
}

static bool port_read(struct port *p)
{
	ssize_t n = read(p->fd, p->buf, p->buf_len);
	u8 *b = p->buf, *end = b + (n > 0 ? n : 0);

	while (b + sizeof(struct bpf_hdr) <= end) {
		struct bpf_hdr *h = (struct bpf_hdr *)b;

		if (h->bh_caplen == h->bh_datalen)
			input(p, b + h->bh_hdrlen, h->bh_caplen);
		b += BPF_WORDALIGN(h->bh_hdrlen + h->bh_caplen);
	}

	return n > 0;
}
#else
static void port_open(struct port *p, const char *name)
{
	struct sock_fprog prog = { ARRAY_SIZE(filter), filter };
	struct sockaddr_ll sll = { .sll_family = AF_PACKET, .sll_protocol = htons(ETH_P_ALL) };
	struct packet_mreq mr = { .mr_type = PACKET_MR_PROMISC };
	int on = 1, len = 8 << 20;

	snprintf(p->name, sizeof(p->name), "%s", name);
	mr.mr_ifindex = sll.sll_ifindex = if_nametoindex(name);
	if (!sll.sll_ifindex)
		die("%s: %s", name, strerror(errno));

	p->fd = socket(AF_PACKET, SOCK_RAW | SOCK_NONBLOCK, 0);
	if (p->fd < 0)
		die("raw socket: %s", strerror(errno));
	if (setsockopt(p->fd, SOL_SOCKET, SO_ATTACH_FILTER, &prog, sizeof(prog)) ||
	    setsockopt(p->fd, SOL_PACKET, PACKET_IGNORE_OUTGOING, &on, sizeof(on)) ||
	    setsockopt(p->fd, SOL_PACKET, PACKET_AUXDATA, &on, sizeof(on)) ||
	    setsockopt(p->fd, SOL_PACKET, PACKET_ADD_MEMBERSHIP, &mr, sizeof(mr)) ||
	    bind(p->fd, (struct sockaddr *)&sll, sizeof(sll)))
		die("%s: %s", name, strerror(errno));
	if (setsockopt(p->fd, SOL_SOCKET, SO_RCVBUFFORCE, &len, sizeof(len)))
		setsockopt(p->fd, SOL_SOCKET, SO_RCVBUF, &len, sizeof(len));
}

static bool port_read(struct port *p)
{
	static u8 buf[70000];
	char ctl[CMSG_SPACE(sizeof(struct tpacket_auxdata))];
	/* room in front for the VLAN tag, which the kernel takes out */
	struct iovec iov = { buf + 4, sizeof(buf) - 4 };
	int i;

	for (i = 0; i < 64; i++) {
		struct msghdr msg = { .msg_iov = &iov, .msg_iovlen = 1,
				      .msg_control = ctl, .msg_controllen = sizeof(ctl) };
		struct cmsghdr *c;
		u8 *f = buf + 4;
		ssize_t n = recvmsg(p->fd, &msg, 0);

		if (n < 14)
			break;
		for (c = CMSG_FIRSTHDR(&msg); c; c = CMSG_NXTHDR(&msg, c)) {
			struct tpacket_auxdata aux;

			if (c->cmsg_level != SOL_PACKET || c->cmsg_type != PACKET_AUXDATA)
				continue;
			memcpy(&aux, CMSG_DATA(c), sizeof(aux));
			if (aux.tp_status & TP_STATUS_VLAN_VALID) {
				u16 tag[2] = { htons(aux.tp_vlan_tpid), htons(aux.tp_vlan_tci) };

				memmove(buf, buf + 4, 12);
				memcpy(buf + 12, tag, 4);
				f = buf;
				n += 4;
			}
		}
		input(p, f, n);
	}

	return i;
}
#endif

/* 1: sent, 0: the queue is full, -1: this PC does not send so long a frame */
static int port_write(struct port *p, const u8 *f, int len)
{
	if (write(p->fd, f, len) == len)
		return 1;
	if (errno == EMSGSIZE)
		return -1;
	if (errno != EAGAIN && errno != ENOBUFS && errno != EINTR)
		die("%s: %s", p->name, strerror(errno));

	return 0;
}

/* ---- small things ------------------------------------------------------- */

static u16 g16(const u8 *p) { return p[0] << 8 | p[1]; }
static u32 g32(const u8 *p) { return (u32)g16(p) << 16 | g16(p + 2); }
static void p16(u8 *p, u16 v) { p[0] = v >> 8; p[1] = v; }
static void p32(u8 *p, u32 v) { p16(p, v >> 16); p16(p + 2, v); }

static u32 sum(const u8 *p, int len, u32 s)
{
	for (; len > 1; p += 2, len -= 2)
		s += g16(p);
	if (len)
		s += *p << 8;
	return (s & 0xffff) + (s >> 16);
}

static u16 fold(u32 s)
{
	while (s >> 16)
		s = (s & 0xffff) + (s >> 16);
	return ~s;
}

static u64 now_us(void)
{
	struct timespec t;

	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec * 1000000ull + t.tv_nsec / 1000;
}

/* ---- the two ends ------------------------------------------------------- */

struct side {
	const char *name;
	struct port *port;
	u8 mac[6];
	u8 peer[6];		/* the router's address on this side */
	bool peer_known;
	int tags;
	u16 tag[2];		/* the outer one first */
	bool pppoe;
	u16 sid;
	u32 ip4;
	u8 ip6[16];
};

/* What was around a received packet */
struct outside {
	struct port *port;
	const u8 *frame;
	int len, tags;
	u16 tag[2], tpid[2];
	bool pppoe;
	u16 sid;
	int ppp_len;
};

static struct port ports[2];
static struct side pc = { "LAN", .mac = { 0x02, 0x00, 0x5e, 0x10, 0x00, 0x01 } };
static struct side isp = { "WAN", .mac = { 0x02, 0x00, 0x5e, 0x10, 0x00, 0x02 } };

#define IP(a, b, c, d)	((u32)(a) << 24 | (b) << 16 | (c) << 8 | (d))

/* Addresses for documentation. The router has .2 and ::2 of the provider's net. */
static const u32 gate4 = IP(198, 51, 100, 1), wan4 = IP(198, 51, 100, 2), far4 = IP(203, 0, 113, 9);
static const u8 gate6[16] = { 0x20, 1, 0xd, 0xb8, 0, 0xff, [15] = 1 };
static const u8 wan6[16] = { 0x20, 1, 0xd, 0xb8, 0, 0xff, [15] = 2 };
static const u8 far6[16] = { 0x20, 1, 0xd, 0xb8, 0, 0xfa, [15] = 9 };
static const u8 lan6[16] = { 0x20, 1, 0xd, 0xb8, 0, 1, [15] = 1 };
static const u8 pc6[16] = { 0x20, 1, 0xd, 0xb8, 0, 1, [15] = 0x10 };
static u32 lan4;

static int asked_dup;		/* somebody else has the address we want */

enum { UP, DOWN };
static const char *const dir_name[] = { "up", "down" };

/* What can be wrong with a packet that came through */
enum {
	E_TAG, E_SESSION, E_PPPLEN, E_LONG, E_SMAC, E_VERSION, E_TTL, E_TOS, E_LEN,
	E_IPSUM, E_ADDR, E_PORT, E_SUM, E_DATA, E_TAIL, E_NUM
};
static const char *const bad_name[] = {
	[E_TAG] = "vlan-tag", [E_SESSION] = "pppoe-session", [E_PPPLEN] = "pppoe-length",
	[E_LONG] = "too-long", [E_SMAC] = "source-mac", [E_VERSION] = "ip-header",
	[E_TTL] = "ttl", [E_TOS] = "tos", [E_LEN] = "ip-length", [E_IPSUM] = "ip-checksum",
	[E_ADDR] = "address", [E_PORT] = "port", [E_SUM] = "l4-checksum", [E_DATA] = "data",
	[E_TAIL] = "bytes-behind",
};

/* Packets that are not like the others, one in 100 */
enum { ODD_NONE, ODD_ZERO, ODD_FRAG, ODD_OPT, ODD_TTL, ODD_LONG, ODD_LONGDF, ODD_NUM, HELLO };
static const char *const odd_name[] = {
	[ODD_NONE] = "", [ODD_ZERO] = "zero", [ODD_FRAG] = "frag", [ODD_OPT] = "opt",
	[ODD_TTL] = "ttl", [ODD_LONG] = "long", [ODD_LONGDF] = "longdf",
};

enum { FIN = 1, SYN = 2, RST = 4, ACK = 16 };

struct flow {
	u16 pc_port, far_port;
	u16 nat_port;		/* the port that the provider sees */
	bool seen[2];		/* a first packet has come through */
	bool open;
	struct {
		u32 next;	/* number of the next packet to send */
		u32 from, to;	/* those that count */
		u32 last;
		u64 got, order;
		int unacked;
	} d[2];
};

#define FLOWS_MAX 64

static struct run {
	bool on;
	int family, flows, size, warm, secs, tos;
	bool tcp, dir[2], odd[ODD_NUM], show;
	double rate;
	u32 id;
	struct flow f[FLOWS_MAX];
	u64 bad[E_NUM], odd_sent[2][ODD_NUM], odd_got[2][ODD_NUM];
	u64 too_big, others, ttl_kept;
	int too_big_mtu, mss[2];
	u8 bad_frame[128];
	int bad_len, bad_kind;
	int ra_life;
	bool ra_prefix;
} r;

static u8 pattern[FRAME_MAX + 256];

/* 16 bytes at the start of every packet's data */
#define MARK 0x6d743431
#define HEAD 16

static int tcp_hdr(void) { return 32; }
static int l4_hdr(void) { return r.tcp ? tcp_hdr() : 8; }
static int ip_hdr(void) { return r.family == 4 ? 20 : 40; }
static int data_len(int size) { return size - ip_hdr() - l4_hdr(); }

static u8 *put_l2(u8 *f, const struct side *s, int family, int ip_len)
{
	int i;

	memcpy(f, s->peer, 6);
	memcpy(f + 6, s->mac, 6);
	f += 12;
	for (i = 0; i < s->tags; i++, f += 4) {
		p16(f, 0x8100);
		p16(f + 2, s->tag[i]);
	}
	if (!s->pppoe) {
		p16(f, family == 4 ? 0x0800 : 0x86dd);
		return f + 2;
	}
	p16(f, 0x8864);
	p16(f + 2, 0x1100);
	p16(f + 4, s->sid);
	p16(f + 6, ip_len + 2);
	p16(f + 8, family == 4 ? 0x0021 : 0x0057);
	return f + 10;
}

static void send_wait(struct side *s, const u8 *f, int len)
{
	u64 end = now_us() + 50000;

	while (!port_write(s->port, f, len) && now_us() < end)
		usleep(50);
}

static u32 pseudo(const u8 *ip, int proto, int len)
{
	return proto + len + (ip[0] >> 4 == 4 ? sum(ip + 12, 8, 0) : sum(ip + 8, 32, 0));
}

/*
 * One packet of a flow. Returns what port_write() does. A long one has the 1500
 * bytes that do not fit into PPPoE.
 */
static int send_packet(struct flow *fl, int dir, u32 n, int odd, int flags)
{
	struct side *s = dir == UP ? &pc : &isp;
	int size = odd == HELLO || (flags & (SYN | RST)) || (r.tcp && flags == ACK && n == ~0u) ? 0 :
		   odd == ODD_LONG || odd == ODD_LONGDF ? 1500 : r.size;
	int data = size ? data_len(size) : odd == HELLO ? HEAD : 0;
	int more = odd != ODD_OPT ? 0 : r.family == 4 ? 4 : 8;
	int proto = r.tcp ? 6 : 17, total, l4_len, ret;
	static u8 f[FRAME_MAX];
	u8 *ip, *l4, *p;

	/* what is more in the header is less in the data */
	data -= more;
	l4_len = l4_hdr() + data;
	total = ip_hdr() + more + l4_len;
	ip = put_l2(f, s, r.family, total);
	l4 = ip + ip_hdr() + more;

	if (r.family == 4) {
		ip[0] = 0x40 | (5 + more / 4);
		ip[1] = r.tos;
		p16(ip + 2, total);
		p16(ip + 4, n);
		p16(ip + 6, odd == ODD_FRAG || odd == ODD_LONG || odd == ODD_ZERO ? 0 : 0x4000);
		ip[8] = odd == ODD_TTL ? 1 : 64;
		ip[9] = proto;
		p16(ip + 10, 0);
		p32(ip + 12, dir == UP ? pc.ip4 : far4);
		p32(ip + 16, dir == UP ? far4 : wan4);
		memset(ip + 20, 1, more);	/* "no operation" */
		p16(ip + 10, fold(sum(ip, 20 + more, 0)));
	} else {
		p32(ip, 6u << 28 | r.tos << 20);
		p16(ip + 4, total - 40);
		ip[6] = more ? 0 : proto;
		ip[7] = odd == ODD_TTL ? 1 : 64;
		memcpy(ip + 8, dir == UP ? pc6 : far6, 16);
		memcpy(ip + 24, dir == UP ? far6 : pc6, 16);
		if (more)	/* a hop-by-hop header with nothing in it */
			memcpy(ip + 40, (u8[]){ proto, 0, 1, 4, 0, 0, 0, 0 }, 8);
	}

	p16(l4, dir == UP ? fl->pc_port : fl->far_port);
	p16(l4 + 2, dir == UP ? fl->far_port : r.family == 4 ? fl->nat_port : fl->pc_port);
	if (r.tcp) {
		u32 step = data_len(r.size);
		/* a pure ACK and an odd one stand behind all that was sent */
		u32 at = flags & SYN ? 0 : 1 + (n == ~0u || odd ? fl->d[dir].next : n) * step;

		p32(l4 + 4, 0x10000000 * (dir + 1) + at);
		p32(l4 + 8, flags & ACK ? 0x10000000 * (2 - dir) + 1 +
			    fl->d[!dir].last * step : 0);
		l4[12] = tcp_hdr() / 4 << 4;
		l4[13] = flags;
		p16(l4 + 14, 65535);
		p32(l4 + 16, 0);
		if (flags & SYN) {	/* segment size, window times 2^14 */
			p32(l4 + 20, 2 << 24 | 4 << 16 | (r.family == 4 ? 1460 : 1440));
			p32(l4 + 24, 1 << 24 | 3 << 16 | 3 << 8 | 14);
			p32(l4 + 28, 0x01010101);
		} else {		/* time stamps, another one in each packet */
			p32(l4 + 20, 0x0101080a);
			p32(l4 + 24, n);
			p32(l4 + 28, 1);
		}
	} else {
		p16(l4 + 4, l4_len);
		p16(l4 + 6, 0);
	}

	if (data) {
		p = l4 + l4_hdr();
		p32(p, MARK);
		p32(p + 4, r.id);
		p[8] = fl - r.f;
		p[9] = dir;
		p[10] = odd;
		p[11] = 0;
		p32(p + 12, n);
		memcpy(p + HEAD, pattern + (n & 255), data - HEAD);
	}

	if (odd != ODD_ZERO) {
		u16 c = fold(sum(l4, l4_len, pseudo(ip, proto, l4_len)));

		p16(l4 + (r.tcp ? 16 : 6), c || r.tcp ? c : 0xffff);
	}

	if (odd == ODD_FRAG) {
		/* a header is 20 bytes and the first part has to be a multiple of 8 */
		int first = (l4_len / 2 + 7) & ~7;
		static u8 g[FRAME_MAX];
		u8 *ip2 = put_l2(g, s, 4, 20 + l4_len - first);

		memcpy(ip2, ip, 20);
		memcpy(ip2 + 20, l4 + first, l4_len - first);
		p16(ip2 + 2, 20 + l4_len - first);
		p16(ip2 + 6, first / 8);
		p16(ip2 + 10, 0);
		p16(ip2 + 10, fold(sum(ip2, 20, 0)));
		ip = put_l2(f, s, 4, 20 + first);
		p16(ip + 2, 20 + first);
		p16(ip + 6, 0x2000);
		p16(ip + 10, 0);
		p16(ip + 10, fold(sum(ip, 20, 0)));
		ret = port_write(s->port, f, ip + 20 + first - f);
		if (ret == 1)
			send_wait(s, g, ip2 + 20 + l4_len - first - g);
		return ret;
	}

	return port_write(s->port, f, ip + total - f);
}

static void bad(int kind, const struct outside *o)
{
	if (!r.bad[kind]++ && !r.bad_len) {
		r.bad_kind = kind;
		r.bad_len = o->len < (int)sizeof(r.bad_frame) ? o->len : (int)sizeof(r.bad_frame);
		memcpy(r.bad_frame, o->frame, r.bad_len);
	}
}

/* ---- ARP and neighbour discovery ---------------------------------------- */

static int same_outside(u8 *f, const struct outside *o, const u8 *dst, const u8 *src)
{
	int i;

	memcpy(f, dst, 6);
	memcpy(f + 6, src, 6);
	for (i = 0; i < o->tags; i++) {
		p16(f + 12 + 4 * i, o->tpid[i]);
		p16(f + 14 + 4 * i, o->tag[i]);
	}
	return 12 + 4 * o->tags;
}

static struct outside outside_of(const struct side *s)
{
	return (struct outside){ .port = s->port, .tags = s->tags,
				 .tag = { s->tag[0], s->tag[1] }, .tpid = { 0x8100, 0x8100 } };
}

/* Is this the net of the LAN or that of the provider? */
static bool is_wan(const struct outside *o)
{
	return pc.port != isp.port ? o->port == isp.port : o->tags > 0;
}

static void send_arp(const struct outside *o, int op, const struct side *s, u32 from,
		     const u8 *to_mac, u32 to)
{
	static const u8 all[6] = { 255, 255, 255, 255, 255, 255 };
	u8 f[80] = {};
	int n = same_outside(f, o, op == 1 ? all : to_mac, s->mac);

	p16(f + n, 0x0806);
	n += 2;
	memcpy(f + n, (u8[]){ 0, 1, 8, 0, 6, 4, 0, op }, 8);
	memcpy(f + n + 8, s->mac, 6);
	p32(f + n + 14, from);
	if (op == 2)
		memcpy(f + n + 18, to_mac, 6);
	p32(f + n + 24, to);
	n += 28;
	send_wait(&(struct side){ .port = o->port }, f, n < 60 ? 60 : n);
}

static void arp_in(const struct outside *o, const u8 *a, int len)
{
	u32 from, to;

	if (len < 28 || g32(a) != 0x00010800)
		return;
	from = g32(a + 14);
	to = g32(a + 24);

	if (g16(a + 6) == 1) {
		if (to == pc.ip4 && !is_wan(o) && from != pc.ip4)
			send_arp(o, 2, &pc, to, a + 8, from);
		else if (to == gate4 && from == wan4)
			send_arp(o, 2, &isp, to, a + 8, from);
		return;
	}
	if (from == lan4 && !memcmp(o->frame, pc.mac, 6)) {
		memcpy(pc.peer, a + 8, 6);
		pc.peer_known = true;
	} else if (from == wan4 && !memcmp(o->frame, isp.mac, 6)) {
		memcpy(isp.peer, a + 8, 6);
		isp.peer_known = true;
	} else if (from == pc.ip4) {
		asked_dup++;
	}
}

static void send_nd(const struct outside *o, int type, const struct side *s, const u8 *from,
		    const u8 *to_mac, const u8 *to, const u8 *target)
{
	u8 f[120] = {}, group[6] = { 0x33, 0x33, 0xff, target[13], target[14], target[15] };
	int n = same_outside(f, o, to_mac ? to_mac : group, s->mac);
	u8 *ip = f + n + 2, *c = ip + 40;

	p16(f + n, 0x86dd);
	p32(ip, 6u << 28);
	p16(ip + 4, 32);
	ip[6] = 58;
	ip[7] = 255;
	memcpy(ip + 8, from, 16);
	if (to) {
		memcpy(ip + 24, to, 16);
	} else {
		memcpy(ip + 24, (u8[]){ 0xff, 2, [11] = 1, 0xff }, 13);
		memcpy(ip + 37, target + 13, 3);
	}
	c[0] = type;
	if (type == 136)
		c[4] = 0x60;		/* asked for, and it counts */
	memcpy(c + 8, target, 16);
	c[24] = type == 136 ? 2 : 1;
	c[25] = 1;
	memcpy(c + 26, s->mac, 6);
	p16(c + 2, fold(sum(c, 32, pseudo(ip, 58, 32))));
	send_wait(&(struct side){ .port = o->port }, f, c + 32 - f);
}

static void icmp6_in(const struct outside *o, const u8 *ip, const u8 *c, int len)
{
	static const u8 none[16];

	if (len < 8)
		return;
	if (c[0] == 2 && !memcmp(o->frame, pc.mac, 6)) {
		r.too_big++;
		r.too_big_mtu = g32(c + 4);
	}
	if (c[0] == 134 && !is_wan(o) && len >= 16) {
		const u8 *opt = c + 16;

		if (g16(c + 6) > r.ra_life)
			r.ra_life = g16(c + 6);
		for (; opt + 8 <= c + len && opt[1]; opt += opt[1] * 8)
			if (opt[0] == 3 && opt + 32 <= c + len && !memcmp(opt + 16, lan6, 4))
				r.ra_prefix = true;
	}
	if (len < 24)
		return;
	if (c[0] == 135 && memcmp(ip + 8, none, 16)) {
		const u8 *t = c + 8;

		if (!memcmp(t, pc6, 16) && !is_wan(o))
			send_nd(o, 136, &pc, t, o->frame + 6, ip + 8, t);
		else if (!memcmp(t, gate6, 16))
			send_nd(o, 136, &isp, t, o->frame + 6, ip + 8, t);
	}
	if (c[0] == 136 && len >= 32 && c[24] == 2) {
		if (!memcmp(c + 8, lan6, 16) && !memcmp(o->frame, pc.mac, 6)) {
			memcpy(pc.peer, c + 26, 6);
			pc.peer_known = true;
		} else if (!memcmp(c + 8, wan6, 16) && !memcmp(o->frame, isp.mac, 6)) {
			memcpy(isp.peer, c + 26, 6);
			isp.peer_known = true;
		}
	}
}

/* ---- the PPPoE server ---------------------------------------------------- */

enum { LCP = 0xc021, IPCP = 0x8021, IPV6CP = 0x8057 };

static struct {
	struct outside o;	/* how the router's frames came */
	u8 mac[6];
	u16 sid;
	bool on;
	u8 id;
	struct {
		u16 proto;
		u8 id;
		bool ours, theirs;	/* agreed to */
		u64 asked;
	} cp[3];
} ppp = { .cp = { { .proto = LCP }, { .proto = IPCP }, { .proto = IPV6CP } } };

static void ppp_send(int proto, int code, int id, const u8 *data, int len)
{
	u8 f[FRAME_MAX] = {};
	int n = same_outside(f, &ppp.o, ppp.mac, isp.mac);

	p16(f + n, 0x8864);
	p16(f + n + 2, 0x1100);
	p16(f + n + 4, ppp.sid);
	p16(f + n + 6, len + 6);
	p16(f + n + 8, proto);
	f[n + 10] = code;
	f[n + 11] = id;
	p16(f + n + 12, len + 4);
	memcpy(f + n + 14, data, len);
	n += 14 + len;
	send_wait(&(struct side){ .port = ppp.o.port }, f, n < 60 ? 60 : n);
}

static void ppp_ask(int i)
{
	u8 lcp[] = { 1, 4, 1492 >> 8, 1492 & 255, 5, 6, 0x4d, 0x54, 0x34, 0x31 };
	u8 v4[] = { 3, 6, 198, 51, 100, 1 };
	u8 v6[] = { 1, 10, 0, 0, 0, 0, 0, 0, 0, 1 };
	const u8 *opt[] = { lcp, v4, v6 };
	const int len[] = { sizeof(lcp), sizeof(v4), sizeof(v6) };

	/* A second question would come when the first is agreed to, and the other
	 * side would begin all over again.
	 */
	if (ppp.cp[i].ours || now_us() - ppp.cp[i].asked < 1000000)
		return;
	ppp.cp[i].asked = now_us();
	ppp.cp[i].id = ++ppp.id;
	ppp_send(ppp.cp[i].proto, 1, ppp.id, opt[i], len[i]);
}

/* Their wishes: what is not known is refused, the address is given */
static void ppp_asked(int i, int id, const u8 *opt, int len)
{
	u8 no[FRAME_MAX], nak[FRAME_MAX];
	int n_no = 0, n_nak = 0, k;

	for (k = 0; k + 2 <= len && opt[k + 1] >= 2 && k + opt[k + 1] <= len; k += opt[k + 1]) {
		const u8 *o = opt + k;

		if (i == 0 ? o[0] == 1 || o[0] == 2 || o[0] == 5 || o[0] == 7 || o[0] == 8 :
		    i == 1 ? o[0] == 3 : o[0] == 1) {
			if (i == 1 && o[1] == 6 && g32(o + 2) != wan4) {
				memcpy(nak + n_nak, o, 6);
				p32(nak + n_nak + 2, wan4);
				n_nak += 6;
			}
		} else {
			memcpy(no + n_no, o, o[1]);
			n_no += o[1];
		}
	}

	if (n_no) {
		ppp_send(ppp.cp[i].proto, 4, id, no, n_no);
	} else if (n_nak) {
		ppp_send(ppp.cp[i].proto, 3, id, nak, n_nak);
	} else {
		ppp_send(ppp.cp[i].proto, 2, id, opt, len);
		ppp.cp[i].theirs = true;
	}
}

static void ppp_in(const struct outside *o, int proto, const u8 *p, int len)
{
	int i, n;

	if (!ppp.on || o->sid != ppp.sid || memcmp(o->frame + 6, ppp.mac, 6) || len < 4)
		return;
	n = g16(p + 2);
	if (n < 4 || n > len)
		return;

	for (i = 0; i < 3 && ppp.cp[i].proto != proto; i++)
		;
	if (i == 3) {		/* "protocol reject", with what came */
		u8 d[FRAME_MAX];

		p16(d, proto);
		memcpy(d + 2, p, n);
		ppp_send(LCP, 8, ++ppp.id, d, n + 2);
		return;
	}

	switch (p[0]) {
	case 1:
		if (ppp.cp[i].theirs && ppp.cp[i].ours) {	/* it starts again */
			ppp.cp[i].theirs = ppp.cp[i].ours = false;
			ppp.cp[i].asked = 0;
		}
		ppp_asked(i, p[1], p + 4, n - 4);
		ppp_ask(i);
		break;
	case 2:
		if (p[1] == ppp.cp[i].id)
			ppp.cp[i].ours = true;
		break;
	case 5:
		ppp_send(proto, 6, p[1], p + 4, n - 4);
		if (!i)
			ppp.on = false;
		break;
	case 9:			/* are you there? */
		if (!i && n >= 8) {
			u8 d[FRAME_MAX];

			memcpy(d, p + 4, n - 4);
			memcpy(d, "MT41", 4);
			ppp_send(LCP, 10, p[1], d, n - 4);
		}
		break;
	}
}

static void discovery_in(const struct outside *o, const u8 *p, int len)
{
	int code = p[1], n = g16(p + 4), i;
	u8 f[FRAME_MAX];
	const u8 *t;

	if (len < 6 || p[0] != 0x11 || n > len - 6)
		return;
	if (code == 0xa7) {	/* the end */
		if (ppp.on && g16(p + 2) == ppp.sid)
			ppp.on = false;
		return;
	}
	if (code != 0x09 && code != 0x19)
		return;

	if (code == 0x19) {
		static u16 sids;

		if (!sids)	/* one with bits in both bytes */
			sids = 0x1200 | (now_us() & 0x7f);
		memcpy(ppp.mac, o->frame + 6, 6);
		ppp.o = *o;
		ppp.sid = ++sids;
		ppp.on = true;
		for (i = 0; i < 3; i++) {
			ppp.cp[i].ours = ppp.cp[i].theirs = false;
			ppp.cp[i].asked = 0;
		}
	}

	i = same_outside(f, o, o->frame + 6, isp.mac);
	p16(f + i, 0x8863);
	p16(f + i + 2, 0x1100 | (code == 0x09 ? 0x07 : 0x65));
	p16(f + i + 4, code == 0x09 ? 0 : ppp.sid);
	i += 8;
	memcpy(f + i, "\x01\x02\x00\x08nat-test", 12);
	i += 12;
	/* give back all that they said */
	for (t = p + 6; t + 4 <= p + 6 + n && t + 4 + g16(t + 2) <= p + 6 + n; t += 4 + g16(t + 2)) {
		if (g16(t) != 0x0101 && g16(t) != 0x0103 && g16(t) != 0x0110)
			continue;
		if (i + 4 + g16(t + 2) > 1500)
			break;
		memcpy(f + i, t, 4 + g16(t + 2));
		i += 4 + g16(t + 2);
	}
	p16(f + 12 + 4 * o->tags + 6, i - (12 + 4 * o->tags) - 8);
	send_wait(&(struct side){ .port = o->port }, f, i < 60 ? 60 : i);
}

static void ppp_tick(void)
{
	int i;

	if (!ppp.on)
		return;
	for (i = 0; i < 3; i++)
		if (!i || (ppp.cp[0].ours && ppp.cp[0].theirs))
			ppp_ask(i);
}

/* ---- the rest of the internet --------------------------------------------- */

/*
 * It is there and refuses every TCP connection. The router's watchdog for the
 * hardware NAT needs that: a gateway that answers ARP and not TCP is a fault for
 * it, after which it switches the hardware NAT off and restarts the router.
 */
static void internet_in(const struct outside *o, const u8 *ip, const u8 *l4, int len)
{
	u8 f[FRAME_MAX] = {}, *q, *c;
	int proto = ip[9], n, l;

	if (proto == 6 && (len < 20 || (l4[13] & (SYN | ACK | RST)) != SYN))
		return;
	if (proto == 1 && (len > 1400 || l4[0] != 8 || g32(ip + 16) != gate4))
		return;
	if (proto != 1 && proto != 6)
		return;

	l = proto == 6 ? 20 : len;
	n = same_outside(f, o, o->frame + 6, isp.mac);
	p16(f + n, o->pppoe ? 0x8864 : 0x0800);
	n += 2;
	if (o->pppoe) {
		p16(f + n, 0x1100);
		p16(f + n + 2, o->sid);
		p16(f + n + 4, 20 + l + 2);
		p16(f + n + 6, 0x0021);
		n += 8;
	}
	q = f + n;
	c = q + 20;
	q[0] = 0x45;
	p16(q + 2, 20 + l);
	p16(q + 6, 0x4000);
	q[8] = 64;
	q[9] = proto;
	memcpy(q + 12, ip + 16, 4);
	memcpy(q + 16, ip + 12, 4);
	p16(q + 10, fold(sum(q, 20, 0)));
	if (proto == 6) {
		memcpy(c, l4 + 2, 2);
		memcpy(c + 2, l4, 2);
		p32(c + 8, g32(l4 + 4) + 1);
		c[12] = 0x50;
		c[13] = RST | ACK;
		p16(c + 16, fold(sum(c, 20, pseudo(q, 6, 20))));
	} else {
		memcpy(c, l4, l);
		c[0] = 0;
		p16(c + 2, 0);
		p16(c + 2, fold(sum(c, l, 0)));
	}
	n += 20 + l;
	send_wait(&(struct side){ .port = o->port }, f, n < 60 ? 60 : n);
}

/* ---- a packet that came through the router ------------------------------- */

/* The first part of a fragmented packet waits for the second */
static struct {
	u16 id;
	int len;
	u8 data[FRAME_MAX];
} part[2];

static void l4_in(const struct outside *o, int dir, const u8 *ip, int ip_len, const u8 *l4,
		  int len, bool whole)
{
	struct flow *fl = NULL;
	int odd = ODD_NONE, hdr = 8, i;
	const u8 *p;
	u32 n;

	if (len < 8)
		return;
	for (i = 0; i < r.flows; i++)
		if (g16(l4 + (dir == UP ? 2 : 0)) == r.f[i].far_port)
			fl = &r.f[i];
	if (!fl) {
		r.others++;
		return;
	}

	if (r.tcp) {
		hdr = len >= 20 ? l4[12] >> 4 << 2 : 0;
		if (hdr < 20 || hdr > len)
			return;
	}
	p = l4 + hdr;
	if (len - hdr >= HEAD) {
		if (g32(p) != MARK) {
			bad(E_DATA, o);
			return;
		}
		if (g32(p + 4) != r.id)		/* late, from the last run */
			return;
		odd = p[10];
	}

	/* the checksum may be missing when it was missing before */
	if ((odd != ODD_ZERO || r.tcp || g16(l4 + 6)) &&
	    fold(sum(l4, len, pseudo(ip, r.tcp ? 6 : 17, len))))
		bad(E_SUM, o);
	if (!r.tcp && g16(l4 + 4) != len)
		bad(E_LEN, o);

	if (dir == UP) {
		if (!fl->seen[UP])
			fl->nat_port = g16(l4);
		if (g16(l4) != fl->nat_port || (r.family == 6 && g16(l4) != fl->pc_port))
			bad(E_PORT, o);
	} else if (g16(l4 + 2) != fl->pc_port) {
		bad(E_PORT, o);
	}
	fl->seen[dir] = true;

	if (r.tcp) {
		if (l4[13] & SYN) {
			for (i = 20; i + 4 <= hdr; )
				if (l4[i] == 2) {
					r.mss[dir] = g16(l4 + i + 2);
					break;
				} else {
					i += l4[i] <= 1 || !l4[i + 1] ? 1 : l4[i + 1];
				}
			if (dir == UP)
				send_packet(fl, DOWN, 0, HELLO + 1, SYN | ACK);
			else
				send_packet(fl, UP, ~0u, ODD_NONE, ACK);
			return;
		}
		if (l4[13] & RST) {
			r.others++;
			return;
		}
		if (dir == UP)
			fl->open = true;
	}
	if (len - hdr < HEAD || odd == HELLO)
		return;

	n = g32(p + 12);
	if (p[8] != fl - r.f || p[9] != dir || memcmp(p + HEAD, pattern + (n & 255), len - hdr - HEAD))
		bad(E_DATA, o);
	if (odd != ODD_NONE) {
		if (odd < ODD_NUM)
			r.odd_got[dir][odd]++;
		return;
	}
	if (whole && ip_len != r.size)
		bad(E_LEN, o);

	if (n >= fl->d[dir].from && n < fl->d[dir].to)
		fl->d[dir].got++;
	if (n + 1 > fl->d[dir].last)
		fl->d[dir].last = n + 1;
	else
		fl->d[dir].order++;
	if (r.tcp && ++fl->d[dir].unacked >= 8) {
		fl->d[dir].unacked = 0;
		if (!r.dir[!dir])
			send_packet(fl, !dir, ~0u, ODD_NONE, ACK);
	}
}

static void ip_in(const struct outside *o, int family, const u8 *ip, int room)
{
	const u8 *l4;
	int dir, proto, len, hdr, ttl, tos, frag = 0;
	bool ours;

	if (room < (family == 4 ? 20 : 40))
		return;
	if (ip[0] >> 4 != family) {
		if (r.on)
			bad(E_VERSION, o);
		return;
	}

	if (family == 4) {
		hdr = (ip[0] & 15) * 4;
		len = g16(ip + 2);
		proto = ip[9];
		ttl = ip[8];
		tos = ip[1];
		frag = g16(ip + 6) & 0x3fff;
	} else {
		hdr = 40;
		len = g16(ip + 4) + 40;
		proto = ip[6];
		ttl = ip[7];
		tos = g16(ip) >> 4 & 255;
		if (!proto && room >= 48) {
			proto = ip[40];
			hdr += 8 + ip[41] * 8;
		}
	}
	if (hdr < 20 || len < hdr || len > room)
		return;
	l4 = ip + hdr;

	if (family == 6 && proto == 58) {
		icmp6_in(o, ip, l4, len - hdr);
		return;
	}
	if (family == 4 && proto == 1 && len - hdr >= 8 && l4[0] == 3 && l4[1] == 4 &&
	    !memcmp(o->frame, pc.mac, 6)) {
		r.too_big++;
		r.too_big_mtu = g16(l4 + 6);
		return;
	}

	if (family == 4 && g32(ip + 16) != far4 && !memcmp(o->frame, isp.mac, 6)) {
		internet_in(o, ip, l4, len - hdr);
		return;
	}

	if (!r.on || family != r.family || proto != (r.tcp ? 6 : 17))
		return;
	/* ours goes to the far end, or comes from it */
	if (family == 4 ? g32(ip + 16) == far4 : !memcmp(ip + 24, far6, 16))
		dir = UP;
	else if (family == 4 ? g32(ip + 12) == far4 : !memcmp(ip + 8, far6, 16))
		dir = DOWN;
	else
		return;

	ours = dir == UP ? !memcmp(o->frame, isp.mac, 6) : !memcmp(o->frame, pc.mac, 6);
	if (!ours) {
		bad(E_ADDR, o);
		return;
	}

	{
		const struct side *s = dir == UP ? &isp : &pc;
		int end = o->pppoe ? o->ppp_len - 2 : room;

		if (o->tags != s->tags || (s->tags && (o->tag[0] != s->tag[0] || o->tpid[0] != 0x8100)) ||
		    (s->tags > 1 && (o->tag[1] != s->tag[1] || o->tpid[1] != 0x8100)))
			bad(E_TAG, o);
		if (o->pppoe != s->pppoe || o->sid != s->sid)
			bad(E_SESSION, o);
		if (o->pppoe && o->ppp_len != len + 2)
			bad(E_PPPLEN, o);
		if (len > (s->pppoe ? 1492 : 1500))
			bad(E_LONG, o);
		if (memcmp(o->frame + 6, s->peer, 6))
			bad(E_SMAC, o);
		/* a short frame is filled up to 60 bytes, with the tags or without */
		if (end > len && o->len > 60 + 4 * o->tags)
			bad(E_TAIL, o);
	}
	/* The kernel takes UDP packets together that come in fast (fraglist GRO) and
	 * then counts down the TTL of the first one only.
	 */
	if (ttl == 64)
		r.ttl_kept++;
	else if (ttl != 63)
		bad(E_TTL, o);
	if (tos != r.tos)
		bad(E_TOS, o);
	if (family == 4 && fold(sum(ip, hdr, 0)))
		bad(E_IPSUM, o);
	if (family == 4 ? g32(ip + (dir == UP ? 12 : 16)) != (dir == UP ? wan4 : pc.ip4) :
			  memcmp(ip + (dir == UP ? 8 : 24), pc6, 16))
		bad(E_ADDR, o);

	if (frag & 0x2000) {
		part[dir].id = g16(ip + 4);
		part[dir].len = len - hdr;
		memcpy(part[dir].data, l4, len - hdr);
		return;
	}
	if (frag) {
		int have = part[dir].len;

		if (part[dir].id != g16(ip + 4) || have != frag * 8 ||
		    have + len - hdr > FRAME_MAX) {
			r.others++;
			return;
		}
		memcpy(part[dir].data + have, l4, len - hdr);
		part[dir].len = 0;
		l4_in(o, dir, ip, len, part[dir].data, have + len - hdr, false);
		return;
	}
	l4_in(o, dir, ip, len, l4, len - hdr, true);
}

static void input(struct port *port, const u8 *f, int len)
{
	struct outside o = { .port = port, .frame = f, .len = len };
	int off = 12, type;

	if (len < 14 || len > FRAME_MAX)
		return;
	if (!(f[0] & 1) && memcmp(f, pc.mac, 6) && memcmp(f, isp.mac, 6))
		return;

	while ((type = g16(f + off)) == 0x8100 || type == 0x88a8) {
		if (o.tags == 2 || off + 6 > len)
			return;
		o.tpid[o.tags] = type;
		o.tag[o.tags++] = g16(f + off + 2);
		off += 4;
	}
	off += 2;

	switch (type) {
	case 0x0806:
		arp_in(&o, f + off, len - off);
		return;
	case 0x8863:
		if (len - off >= 6)
			discovery_in(&o, f + off, len - off);
		return;
	case 0x8864:
		if (len - off < 8 || g16(f + off) != 0x1100)
			return;
		o.pppoe = true;
		o.sid = g16(f + off + 2);
		o.ppp_len = g16(f + off + 4);
		type = g16(f + off + 6);
		off += 8;
		if (o.ppp_len < 2 || o.ppp_len - 2 > len - off)
			return;
		if (type == 0x0021 || type == 0x0057)
			ip_in(&o, type == 0x0021 ? 4 : 6, f + off, len - off);
		else
			ppp_in(&o, type, f + off, o.ppp_len - 2);
		return;
	case 0x0800:
	case 0x86dd:
		ip_in(&o, type == 0x0800 ? 4 : 6, f + off, len - off);
	}
}

/* ---- a run ---------------------------------------------------------------- */

static bool read_all(void)
{
	bool any = port_read(&ports[0]);

	if (isp.port != pc.port)
		any |= port_read(isp.port);
	return any;
}

static void idle(int ms)
{
	struct pollfd p[2] = { { pc.port->fd, POLLIN, 0 }, { isp.port->fd, POLLIN, 0 } };

	ppp_tick();
	poll(p, 2, ms);
	read_all();
}

/* Asks again and again until it is so, or for this long */
#define UNTIL(cond, secs, ask) ({ \
	u64 _end = now_us() + (secs) * 1000000ull, _next = 0; \
	while (!(cond) && now_us() < _end) { \
		if (now_us() >= _next) { \
			ask; \
			_next = now_us() + 200000; \
		} \
		idle(20); \
	} \
	(cond); })

static bool ppp_up(void)
{
	return ppp.on && ppp.cp[0].ours && ppp.cp[0].theirs && ppp.cp[1].ours && ppp.cp[1].theirs;
}

static void ask_for(struct side *s)
{
	struct outside o = outside_of(s);

	if (r.family == 4)
		send_arp(&o, 1, s, s == &pc ? pc.ip4 : gate4, NULL, s == &pc ? lan4 : wan4);
	else
		send_nd(&o, 135, s, s == &pc ? pc6 : gate6, NULL, NULL, s == &pc ? lan6 : wan6);
}

static const char *run(FILE *out)
{
	u64 t0, start, end, sent_from = 0, sent_to = 0, now, due = 0, done = 0, busy = 0;
	int i, d, k, turn = 0, odd = 0;
	double per_us;
	bool full;

	r.id = now_us();
	isp.peer_known = pc.peer_known = false;
	if (isp.pppoe) {
		if (!UNTIL(ppp_up() && (r.family == 4 || (ppp.cp[2].ours && ppp.cp[2].theirs)), 5, ))
			return "the router has no PPPoE session with us";
		memcpy(isp.peer, ppp.mac, 6);
		isp.peer_known = true;
		isp.sid = ppp.sid;
	}

	asked_dup = 0;
	if (r.family == 4) {
		struct outside o = outside_of(&pc);

		send_arp(&o, 1, &pc, 0, NULL, pc.ip4);
		UNTIL(asked_dup, 1, );
		if (asked_dup)
			return "somebody in the LAN has the address pc4 already";
	}
	if (!UNTIL(pc.peer_known, 5, ask_for(&pc)))
		return "the router does not answer in the LAN";
	if (!UNTIL(isp.peer_known, 5, ask_for(&isp)))
		return "the router does not answer on the WAN side";

	/* some network cards of PCs send no frame with a tag and 1500 bytes */
	for (;;) {
		u8 f[FRAME_MAX] = {};
		int len = put_l2(f, &isp, r.family, r.size) - f + r.size;

		memcpy(f, isp.mac, 6);
		p16(f + 12 + 4 * isp.tags, 0x88b5);	/* a type for experiments */
		if (port_write(isp.port, f, len) >= 0)
			break;
		r.size -= 2;
		if (r.size < 1000)
			return "this PC sends no long frames";
	}

	r.on = true;
	for (i = 0; i < r.flows; i++) {
		struct flow *fl = &r.f[i];

		fl->pc_port = 40000 + (r.id >> 4) % 20000 + i;
		fl->far_port = 5001 + i;
		if (r.tcp) {
			if (!UNTIL(fl->open, 3, send_packet(fl, UP, 0, HELLO + 1, SYN)))
				return fl->seen[UP] ? "no answer comes back through the router" :
						      "nothing comes through the router";
		} else if (!UNTIL(fl->seen[UP], 3, send_packet(fl, UP, 0, HELLO, 0))) {
			return "nothing comes through the router";
		} else if (!UNTIL(fl->seen[DOWN], 3, send_packet(fl, DOWN, 0, HELLO, 0))) {
			return "no answer comes back through the router";
		}
	}

	per_us = r.rate / (r.size * 8);		/* Mbit/s are bits in a microsecond */
	t0 = now_us();
	start = t0 + r.warm * 1000000ull;
	end = start + r.secs * 1000000ull;
	for (;;) {
		now = now_us();
		if (!sent_from && now >= start) {
			for (i = 0; i < r.flows; i++)
				for (d = 0; d < 2; d++)
					r.f[i].d[d].from = r.f[i].d[d].next;
			for (i = 0; i < r.flows; i++)
				for (d = 0; d < 2; d++)
					r.f[i].d[d].to = ~0u;
			sent_from = now;
		}
		if (now >= end)
			break;

		due = (now - t0) * per_us;
		if (due > done + 400)		/* too slow: do not make up for it */
			done = due - 400;
		full = false;
		for (k = 0; k < 16 && done < due && !full; k++, done++) {
			struct flow *fl = &r.f[turn++ % r.flows];

			for (d = 0; d < 2; d++) {
				if (!r.dir[d])
					continue;
				if (send_packet(fl, d, fl->d[d].next, ODD_NONE, ACK) != 1) {
					full = true;
					busy++;
					break;
				}
				fl->d[d].next++;
				if (!sent_from || turn % 100)
					continue;
				/* one of the odd ones, each kind in its turn */
				for (i = 0; i < ODD_NUM; i++) {
					odd = (odd + 1) % ODD_NUM;
					if (!r.odd[odd])
						continue;
					if (send_packet(fl, d, r.odd_sent[d][odd], odd, ACK) == 1)
						r.odd_sent[d][odd]++;
					break;
				}
			}
		}
		if (!read_all() && done >= due)
			usleep(100);
	}
	sent_to = now;
	for (i = 0; i < r.flows; i++)
		for (d = 0; d < 2; d++)
			r.f[i].d[d].to = r.f[i].d[d].next;
	UNTIL(false, 1, );
	if (r.tcp)
		for (i = 0; i < r.flows; i++) {
			send_packet(&r.f[i], UP, ~0u, ODD_NONE, RST | ACK);
			send_packet(&r.f[i], DOWN, ~0u, ODD_NONE, RST | ACK);
		}
	r.on = false;

	fprintf(out, "size %d\n", r.size);
	for (d = 0; d < 2; d++) {
		u64 sent = 0, got = 0, order = 0;

		if (!r.dir[d])
			continue;
		for (i = 0; i < r.flows; i++) {
			sent += r.f[i].d[d].to - r.f[i].d[d].from;
			got += r.f[i].d[d].got;
			order += r.f[i].d[d].order;
		}
		fprintf(out, "%s mbit=%.0f sent=%llu lost=%llu order=%llu\n", dir_name[d],
			got * r.size * 8.0 / (sent_to - sent_from), (unsigned long long)sent,
			(unsigned long long)(sent - got), (unsigned long long)order);
		for (i = 1; i < ODD_NUM; i++)
			if (r.odd[i])
				fprintf(out, "odd %s %s sent=%llu got=%llu\n", dir_name[d], odd_name[i],
					(unsigned long long)r.odd_sent[d][i],
					(unsigned long long)r.odd_got[d][i]);
	}
	if (busy)
		fprintf(out, "busy %llu\n", (unsigned long long)busy);
	if (r.tcp)
		fprintf(out, "mss up=%d down=%d\n", r.mss[UP], r.mss[DOWN]);
	if (r.too_big)
		fprintf(out, "toobig n=%llu mtu=%d\n", (unsigned long long)r.too_big, r.too_big_mtu);
	if (r.others)
		fprintf(out, "others %llu\n", (unsigned long long)r.others);
	if (r.ttl_kept)
		fprintf(out, "ttl-kept %llu\n", (unsigned long long)r.ttl_kept);
	if (r.ra_prefix)
		fprintf(out, "warning the router tells the LAN about our test addresses, for %d s\n", r.ra_life);
	for (i = 0; i < E_NUM; i++)
		if (r.bad[i])
			fprintf(out, "bad %s=%llu\n", bad_name[i], (unsigned long long)r.bad[i]);
	if (r.bad_len) {
		fprintf(out, "frame %s ", bad_name[r.bad_kind]);
		for (i = 0; i < r.bad_len; i++)
			fprintf(out, "%02x", r.bad_frame[i]);
		fputc('\n', out);
	}

	return NULL;
}

/* run lan4=<router> pc4=<free address> [ip=4|6] [l4=udp|tcp] [dir=up|down|both]
 *     [vlan=<n>[,<inner>]] [pppoe=0|1] [size=<IP bytes>] [rate=<Mbit/s>]
 *     [flows=<n>] [warm=<s>] [secs=<s>] [tos=<n>] [odd=zero,frag,opt,ttl,long,longdf]
 */
static const char *order(char *line, FILE *out)
{
	const char *cmd = strtok(line, " \n");
	char *w, *v;
	int i;

	if (!cmd || !strcmp(cmd, "hello")) {
		fprintf(out, "LAN %s WAN %s\n", pc.port->name, isp.port->name);
		return NULL;
	}
	if (!strcmp(cmd, "quit"))
		exit(0);
	if (!strcmp(cmd, "pppoe")) {
		if (!UNTIL(ppp_up(), 30, ))
			return "no PPPoE session";
		fprintf(out, "session %d\n", ppp.sid);
		return NULL;
	}
	if (strcmp(cmd, "run"))
		return "what?";

	memset(&r, 0, sizeof(r));
	r.family = 4;
	r.flows = 1;
	r.rate = 900;
	r.warm = 3;
	r.secs = 6;
	r.dir[DOWN] = true;
	isp.tags = 0;
	isp.pppoe = false;
	isp.sid = 0;
	while ((w = strtok(NULL, " \n"))) {
		v = strchr(w, '=');
		if (!v)
			return "every word but the first needs a =";
		*v++ = 0;
		if (!strcmp(w, "lan4") || !strcmp(w, "pc4")) {
			struct in_addr a;

			if (inet_pton(AF_INET, v, &a) != 1)
				return "not an address";
			*(w[0] == 'l' ? &lan4 : &pc.ip4) = ntohl(a.s_addr);
		} else if (!strcmp(w, "ip")) {
			r.family = atoi(v);
		} else if (!strcmp(w, "l4")) {
			r.tcp = !strcmp(v, "tcp");
		} else if (!strcmp(w, "dir")) {
			r.dir[UP] = strcmp(v, "down");
			r.dir[DOWN] = strcmp(v, "up");
		} else if (!strcmp(w, "vlan")) {
			isp.tag[0] = atoi(v);
			isp.tags = !!isp.tag[0];
			v = strchr(v, ',');
			if (v)
				isp.tag[isp.tags++] = atoi(v + 1);
		} else if (!strcmp(w, "pppoe")) {
			isp.pppoe = atoi(v);
		} else if (!strcmp(w, "size")) {
			r.size = atoi(v);
		} else if (!strcmp(w, "rate")) {
			r.rate = atof(v);
		} else if (!strcmp(w, "flows")) {
			r.flows = atoi(v);
		} else if (!strcmp(w, "warm")) {
			r.warm = atoi(v);
		} else if (!strcmp(w, "secs")) {
			r.secs = atoi(v);
		} else if (!strcmp(w, "tos")) {
			r.tos = strtol(v, NULL, 0) & 255;
		} else if (!strcmp(w, "odd")) {
			for (i = 1; i < ODD_NUM; i++) {
				char *at = strstr(v, odd_name[i]);
				size_t n = strlen(odd_name[i]);

				/* "long" is also the start of "longdf" */
				if (at && i == ODD_LONG && at[n] == 'd')
					at = strstr(at + n, odd_name[i]);
				r.odd[i] = at;
			}
		} else {
			return "a word that I do not know";
		}
	}
	if (!r.size)
		r.size = isp.pppoe ? 1492 : 1500;
	if (!pc.ip4 || !lan4 || (r.family != 4 && r.family != 6) || r.flows < 1 ||
	    r.flows > FLOWS_MAX || r.size < 200 || r.size > 1500 || r.rate < 0.1 || r.secs < 1)
		return "a value that cannot be";
	if (pc.port == isp.port && !isp.tags && !isp.pppoe)
		return "with one cable the WAN needs a tag or PPPoE";
	if (r.tcp)
		r.odd[ODD_ZERO] = false;
	if (r.family == 6)
		r.odd[ODD_ZERO] = r.odd[ODD_FRAG] = false;

	return run(out);
}

/* ---- control -------------------------------------------------------------- */

static int control(const char *path, struct sockaddr_un *a)
{
	int fd = socket(AF_UNIX, SOCK_STREAM, 0);

	if (fd < 0 || strlen(path) >= sizeof(a->sun_path))
		die("%s: cannot be", path);
	memset(a, 0, sizeof(*a));
	a->sun_family = AF_UNIX;
	strcpy(a->sun_path, path);
	return fd;
}

static int serve(int argc, char **argv)
{
	const char *uid = getenv("SUDO_UID"), *gid = getenv("SUDO_GID");
	struct sockaddr_un a;
	unsigned int i;
	int fd;

	for (i = 0; i < sizeof(pattern); i++)
		pattern[i] = i * 167 + (i >> 8);

	port_open(&ports[0], argv[3]);
	pc.port = isp.port = &ports[0];
	if (argc > 4 && strcmp(argv[3], argv[4])) {
		port_open(&ports[1], argv[4]);
		isp.port = &ports[1];
	}

	/* the rest needs no rights */
	if (!getuid() && uid && gid &&
	    (setgroups(0, NULL) || setgid(atoi(gid)) || setuid(atoi(uid))))
		die("cannot give up root");
	signal(SIGPIPE, SIG_IGN);
	alarm(3 * 3600);

	fd = control(argv[2], &a);
	unlink(argv[2]);
	umask(0077);
	if (bind(fd, (struct sockaddr *)&a, sizeof(a)) || listen(fd, 4))
		die("%s: %s", argv[2], strerror(errno));
	printf("ready, for 3 hours at most\n");
	fflush(stdout);

	for (;;) {
		struct pollfd p[3] = { { fd, POLLIN, 0 }, { ports[0].fd, POLLIN, 0 },
				       { isp.port->fd, POLLIN, 0 } };
		char line[512];
		const char *err;
		FILE *c;
		int n;

		poll(p, 3, 500);
		read_all();
		ppp_tick();
		if (!(p[0].revents & POLLIN))
			continue;
		n = accept(fd, NULL, NULL);
		if (n < 0)
			continue;
		c = fdopen(n, "w");
		/* our own "do" writes it in one piece */
		n = read(n, line, sizeof(line) - 1);
		if (n > 0) {
			line[n] = 0;
			err = order(line, c);
			r.on = false;
			if (err)
				fprintf(c, "error %s\n", err);
			else
				fprintf(c, "end\n");
		}
		fclose(c);
	}
}

static int order_send(int argc, char **argv)
{
	struct sockaddr_un a;
	int fd = control(argv[2], &a), i, n = 0, rc = 1;
	char line[512];
	FILE *c;

	if (connect(fd, (struct sockaddr *)&a, sizeof(a)))
		die("%s: %s, is it running?", argv[2], strerror(errno));
	for (i = 3; i < argc && n < (int)sizeof(line); i++)
		n += snprintf(line + n, sizeof(line) - n, "%s ", argv[i]);
	if (n >= (int)sizeof(line) || write(fd, line, n) != n)
		die("the order is too long");
	c = fdopen(fd, "r");
	while (fgets(line, sizeof(line), c)) {
		if (!strcmp(line, "end\n"))
			rc = 0;
		else
			fputs(line, stdout);
	}
	return rc;
}

int main(int argc, char **argv)
{
	if (argc >= 4 && !strcmp(argv[1], "serve"))
		return serve(argc, argv);
	if (argc >= 4 && !strcmp(argv[1], "do"))
		return order_send(argc, argv);
	die("usage: %s serve <control file> <LAN socket> [<WAN socket>]\n"
	    "       %s do <control file> run|pppoe|hello|quit ...", argv[0], argv[0]);
}
