/* The kernel side of tests/switch.sh: as much of it as the functions need. */
#include <stdbool.h>
#include <stdio.h>
#include <string.h>

typedef unsigned char u8;
typedef unsigned short u16;
typedef unsigned int u32;
#define BIT(n) (1u << (n))
#define __ffs(x) (__builtin_ffs(x) - 1)

enum { ID_MT7530, ID_MT7621, ID_MT7531, ID_MT7988, ID_EN7581, ID_AN7583, ID_EN7528, ID_EN7523 };
enum { CPU = 6, LAN = 0x1e };	/* port 6, and ports 1 to 4 */

struct dsa_mac_addr { u8 addr[6]; u16 vid; };
struct dsa_port { int index; struct dsa_port *cpu_dp; int addr_lists_lock; struct dsa_mac_addr mdbs; };
struct mt7530_priv { int id; int reg_mutex; u8 active_cpu_ports; };
struct dsa_switch { struct mt7530_priv *priv; };
struct net_device { struct dsa_port *dsa_ptr; };
struct switchdev_obj_port_mdb { const u8 *addr; u16 vid; };
struct dsa_db { int none; };

static struct dsa_port ports[7];
static struct mt7530_priv priv = { .id = ID_EN7523 };
static struct dsa_switch sw = { &priv };

/* the group's entry in the switch, 0: none; and the forward register */
static u32 entry, mfc, wanted;

#define dsa_to_port(ds, n) (&ports[n])
#define dsa_port_is_cpu(dp) ((dp)->index == CPU)
#define dsa_port_is_user(dp) (!dsa_port_is_cpu(dp))
#define dsa_user_ports(ds) LAN
#define mutex_lock(m) (++*(m))
#define mutex_unlock(m) (--*(m))
#define lockdep_assert_held(m) ((void)0)
/* the host's groups: one at most here */
#define list_for_each_entry(a, head, list) for (a = (head)->vid != 0xffff ? (head) : NULL; a; a = NULL)
#define ether_addr_equal(a, b) (!memcmp(a, b, 6))

enum { STATIC_EMP, STATIC_ENT = 3 };
enum { MT7530_FDB_READ, MT7530_FDB_WRITE };
enum { MT7530_ATRD, PORT_MAP = 4, PORT_MAP_MASK = 0xff, MT753X_MFC = 0x10 };
#define MT7530_CPU_EN BIT(7)
#define MT7530_CPU_PORT_MASK 0x70
#define MT7530_CPU_PORT(x) ((x) << 4)

static void mt7530_fdb_write(struct mt7530_priv *p, u16 vid, u8 mask, const u8 *addr, u8 aging, u8 type)
{
	wanted = type == STATIC_ENT ? mask : 0;
}

static int mt7530_fdb_cmd(struct mt7530_priv *p, int cmd, u32 *rsp)
{
	if (cmd == MT7530_FDB_WRITE)
		entry = wanted;
	return cmd == MT7530_FDB_READ && !entry ? -1 : 0;
}

static u32 mt7530_read(struct mt7530_priv *p, u32 reg) { return entry << PORT_MAP; }
static void mt7530_rmw(struct mt7530_priv *p, u32 reg, u32 mask, u32 set) { mfc = (mfc & ~mask) | set; }

#include "driver.c"

static const u8 group[6] = { 1, 0, 0x5e, 1, 2, 3 };
static int bad;

static void is(const char *what, u32 want, u32 got)
{
	printf("%s %s", got == want ? "ok   " : "BAD  ", what);
	printf(got == want ? "\n" : ": %#x, wanted %#x\n", got, want);
	bad |= got != want;
}

static void member(int port, bool in)
{
	struct switchdev_obj_port_mdb mdb = { group, 0 };

	/* DSA puts the host's group on its list after the switch has it and
	 * takes it off after the switch lost it */
	if (in)
		mt7530_port_mdb_add(&sw, port, &mdb, (struct dsa_db){ 0 });
	else
		mt7530_port_mdb_del(&sw, port, &mdb, (struct dsa_db){ 0 });
	if (port == CPU)
		ports[CPU].mdbs.vid = in ? 0 : 0xffff;
}

int main(void)
{
	struct net_device eth0 = { &ports[CPU] };
	int i;

	for (i = 0; i < 7; i++)
		ports[i] = (struct dsa_port){ .index = i, .cpu_dp = &ports[CPU] };
	memcpy(ports[CPU].mdbs.addr, group, 6);
	ports[CPU].mdbs.vid = 0xffff;

	member(1, true);
	is("a group joined on LAN 1 reaches the CPU, so WiFi, too", BIT(1) | BIT(CPU), entry);
	member(2, true);
	member(1, false);
	is("LAN 2 joined, LAN 1 left", BIT(2) | BIT(CPU), entry);
	member(2, false);
	is("the last one left: the entry is gone", 0, entry);

	member(CPU, true);
	member(3, true);
	member(3, false);
	is("the router itself stays a member", BIT(CPU), entry);
	member(3, true);
	member(CPU, false);
	is("the router left, LAN 3 stays", BIT(3) | BIT(CPU), entry);
	member(3, false);
	is("nobody left", 0, entry);

	mfc = 0x40404000;
	mt753x_conduit_state_change(&sw, &eth0, true);
	is("trapped frames go to the CPU port, the value stock writes", 0x404040e0, mfc);
	mt753x_conduit_state_change(&sw, &eth0, false);
	is("and nowhere while eth0 is down", 0x40404000, mfc);
	is("locks are released", 0, priv.reg_mutex | ports[CPU].addr_lists_lock);

	puts(bad ? "" : "All passed.");
	return bad;
}
