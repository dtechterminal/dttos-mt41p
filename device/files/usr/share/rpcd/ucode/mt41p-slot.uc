// rpcd ucode plugin for the web UI's firmware page and its trial banner
// (cortex/slot.js) on the GX Group MT41P. The UI knows one object name,
// "g2425g.slot", so this answers under it, with the fields of the Nokia
// G-2425G's plugin (configs/files/usr/share/rpcd/ucode/g2425g-slot.uc in the
// parent, not in this image).
//
//   status                -> { available, state, check_failed, record, deadman, max_fail,
//                              next_slot, default_slot, crashes, can_keep, note }
//   keep      { dry_run } -> { ok, dry_run, output, save_dir, status }
//   revert    { dry_run } -> { ok, dry_run, output, rebooting }
//   keepalive             -> { ok, deadman }
//
// There are no Nokia boot flags here: /sbin/boot-guard and U-Boot decide. Slot
// 'A' is bank 2, the stock firmware, 'B' is bank 1, OpenWrt.
//
//   committed  the next start is OpenWrt again. Also while a start of an image
//              that has worked before is judged, for about a minute, though the
//              next start is stock until that is over. Not in a start that is held
//   checking   a new image that is still judged: the next start is stock until
//              that is over. boot-guard keeps it by itself, so there is nothing
//              to press
//   trial      the next start is stock: an image that was not found good, one
//              that keeps crashing, or one that cannot write the boot flags
//   unknown    nobody can tell what starts next, or U-Boot would stop, or it is
//              OpenWrt again and again without a way back. Also when bank 2 is not
//              whole, and when UBI has found an error and nothing is saved any more:
//              for "committed" and "trial" the UI says that stock comes back, and
//              that all is well
//
// "check_failed" says that a trial is one that was judged and not kept, or whose
// judging was ended: nobody keeps it any more, so a person has to choose. Not when
// somebody asked for stock, and not for an image that cannot write the boot flags,
// which nobody judges.
//
// Without the program for them, after an error of UBI and in a start that was not
// clean ("held", /sbin/boot-guard) the boot flags stay as they are, wherever they
// lead.
//
// "deadman" is the restart at the end of a start that nobody confirms. The UI
// calls it "Automatic return to stock" and shows "More time" for it. It is shown
// whenever that restart comes, also when it does not lead to stock: "next_slot"
// says where it leads. Not for an image that has worked before and can write the
// flags: that ends well by itself, within a minute. Nor when bank 2 is not whole:
// boot-guard goes on with OpenWrt then.
//
// Two fields are ours. "can_keep": "Keep OpenWrt" works. "note": what /sbin/boot-guard
// says about this start, when the UI's own words are not the whole truth, else null.
// The UI does not show them yet (notes/way-back.md, "What the web page cannot say yet").
//
// The words in "record" are the Nokia's, because the UI falls back on them.
// dry_run changes nothing; it is on unless the caller says false.
'use strict';

import { popen, access } from 'fs';

const GUARD = '/sbin/boot-guard';
/* U-Boot tries a bank once */
const MAX_FAIL = 1;

function run(cmd) {
	const p = popen(`${cmd} 2>&1`, 'r');

	if (!p)
		return { rc: -1, out: `cannot run ${cmd}` };

	const out = p.read('all');
	const rc = p.close();

	return { rc, out: trim(out ?? '') };
}

/* "boot-guard state" -> { flash, flags, next, ever, known, crashes, watch,
   remaining, limit, stock, settings, asked }, or null without boot-guard */
function guard() {
	const r = access(GUARD, 'x') ? run(`${GUARD} state`) : null;
	const s = {};

	if (r?.rc !== 0)
		return null;

	for (let line in split(r.out, '\n')) {
		const m = match(line, /^([a-z]+)=([a-z0-9]*)$/);

		if (m)
			s[m[1]] = m[1] in [ 'flash', 'flags', 'settings' ] ? m[2] : m[2] == '' ? null : +m[2];
	}

	return s.flash ? s : null;
}

function status() {
	const g = guard();

	if (!g)
		return { available: false };

	const whole = g.stock == 1, judged = g.watch == 1;
	/* at 0 s the watch is over and restarts the router */
	const checked = judged && g.remaining > 0 && g.flags == 'rw';
	/* the second timer alone does not look at bank 2 */
	const ends = g.watch == 2 || (judged && whole);
	const st = !whole || g.flash == 'error' || !g.next || (g.next == 1 && g.ever == 1) ? 'unknown' :
		g.next == 1 || (g.known == 1 && judged && g.flags == 'rw') ? 'committed' :
		checked && g.known != 1 ? 'checking' : 'trial';
	/* a bank 2 that is not whole is no firmware to start */
	const next = { '1': 'B', '2': whole ? 'A' : null }[g.next] ?? null;
	const dflt = st == 'committed' ? 'B' : next;
	const armed = ends && (st != 'committed' || g.flags != 'rw');
	const plain = whole && g.flash == 'rw' && g.flags == 'rw' && g.settings == 'saved' && st != 'unknown';

	return {
		available: true,
		/* the UI speaks of slot A and B and of an installer otherwise */
		slot_names: { A: 'bank 2', B: 'bank 1' },
		installer: false,
		state: st,
		check_failed: st == 'trial' && g.flags == 'rw' && g.asked != 1,
		record: {
			/* the UI has no word for "nobody can tell". It must not say stock */
			commit: dflt == 'A' ? 0 : 1,
			next_active: { B: 1, A: 0 }[next] ?? -1,
			image0_is_valid: g.stock,
			image1_is_valid: 1,
			boot_fail_num: 0,
			active: 1,
			records_match: true
		},
		deadman: {
			armed,
			window: g.limit,
			remaining: armed ? g.remaining : null
		},
		max_fail: MAX_FAIL,
		next_slot: next,
		default_slot: dflt,
		crashes: g.crashes ?? 0,
		can_keep: g.flags == 'rw',
		note: plain ? null : run(`${GUARD} status`).out
	};
}

function log(msg) {
	system([ 'logger', '-t', 'mt41p-slot', msg ]);
}

const NO_GUARD = 'There is no /sbin/boot-guard in this image.';

/* why nothing can be changed, and what happens instead */
const read_only = (g) => `${g.flash == 'rw' ? 'This image cannot write the boot flags' : 'The flash cannot be written now'}, so the boot flags stay as they are. ${run(`${GUARD} status`).out}`;

const methods = {
	status: {
		call: function() {
			return status();
		}
	},

	keep: {
		args: { dry_run: true },
		call: function(req) {
			const dry = req.args?.dry_run !== false;
			const g = guard();

			if (!g)
				return { ok: false, dry_run: dry, output: NO_GUARD };
			if (g.flags != 'rw')
				return { ok: false, dry_run: dry, output: read_only(g) + (g.watch > 0 ? ' "More time" in Settings > System > Firmware keeps OpenWrt until the next restart.' : '') };
			if (!g.next)
				return { ok: false, dry_run: dry, output: 'The U-Boot environment cannot be read.' };
			if (dry)
				return { ok: true, dry_run: true, output: 'boot flags: active_image=1 new_image=1 boot_try=1' };

			const r = run(`${GUARD} keep`);

			log(`keep: ${r.rc == 0 ? 'done' : 'FAILED: ' + r.out}`);

			/* save_dir: the UI says where the old state was saved */
			return { ok: r.rc == 0, dry_run: false, output: r.out, save_dir: 'the system log', status: status() };
		}
	},

	revert: {
		args: { dry_run: true },
		call: function(req) {
			const dry = req.args?.dry_run !== false;
			const g = guard();

			if (!g)
				return { ok: false, dry_run: dry, output: NO_GUARD, rebooting: false };
			if (g.stock != 1)
				return { ok: false, dry_run: dry, output: `There is no stock firmware in bank 2 that is whole. ${run(`${GUARD} status`).out}`, rebooting: false };
			if (g.flags != 'rw' && g.next != 2)
				return { ok: false, dry_run: dry, output: read_only(g), rebooting: false };
			if (dry)
				return { ok: true, dry_run: true, output: g.flags == 'rw' ? 'boot flags: active_image=2 new_image=2 boot_try=-1, then a restart' : 'a restart', rebooting: false };

			const r = run(`${GUARD} stock later`);

			log(`return to stock: ${r.rc == 0 ? 'restarting' : 'FAILED: ' + r.out}`);
			/* in 3 seconds, so that this answer gets out. Not "-x /bin/sh":
			   start-stop-daemon would do nothing, as shell scripts run */
			if (r.rc == 0)
				system('start-stop-daemon -S -b -x /sbin/reboot -- -d 3');

			return { ok: r.rc == 0, dry_run: false, output: r.out, rebooting: r.rc == 0 };
		}
	},

	/* "More time". An image that cannot write the boot flags stays until the next
	   restart. One that can has as much time again as at the start: "Keep
	   OpenWrt" is a button of its own there. */
	keepalive: {
		call: function() {
			const g = guard();
			const ok = !!g && run(`${GUARD} ${g.flags == 'rw' ? 'more' : 'keep'}`).rc == 0;

			return { ok, deadman: status().deadman };
		}
	}
};

return { 'g2425g.slot': methods };
