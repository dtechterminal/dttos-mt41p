// What the firmware page says to the owner: runs the slot.js of an image, and prints
// the sentences, rows and buttons it makes out of an answer of the router. For
// tests/flash-vm.py, which knows what is true.
//
//   gjs page.js <slot.js> <file with the answer of "ubus call g2425g.slot status">
//
// Nothing of LuCI is here but what slot.js uses while it draws.
const GLib = imports.gi.GLib;
const read = (file) => new TextDecoder().decode(GLib.file_get_contents(file)[1]);

String.prototype.format = function(...args) {
	return this.replace(/%[sd]/g, () => String(args.shift()));
};

const E = (tag, attr, kids) => ({ tag, kids: Array.isArray(kids) ? kids : Array.isArray(attr) ? attr : kids == null ? [] : [ kids ] });
const pair = (n) => n.tag == 'div' && n.kids.length == 2;
const text = (n) => {
	if (n == null || n === '')
		return '';
	if (typeof n == 'string')
		return n;

	const all = n.kids.map(text).filter((s) => s).join(pair(n) ? ': ' : ' ').replace(/ +/g, ' ').trim();

	return n.tag == 'button' ? `[${all}]` : all;
};

const page = new Function('baseclass', 'dom', 'ui', 'rpc', 'data', 'E', '_', 'L', read(ARGV[0]).replace(/^'require .*$/mg, ''))(
	{ extend: (o) => o }, {}, {}, { declare: () => () => null }, { icon: () => '' }, E, (s) => s,
	{ url: (s) => s, resolveDefault: () => null });
const s = JSON.parse(read(ARGV[1]));

s._at = Date.now();
for (const part of page.card(s, null).kids)
	for (const line of (part && part.kids) || [])
		if (text(line))
			print(text(line));
if (page.isTrial(s))
	print(`Dashboard: ${page.countdown(s)}`);
else if (page.isChecking && page.isChecking(s))
	print(`Dashboard: ${page.checkingText(s)}`);
