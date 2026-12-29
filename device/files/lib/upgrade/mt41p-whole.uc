// Is the stock firmware in bank 2 whole? For mt41p-bank.sh:
//   ucode mt41p-whole.uc <number of the volume boot2> <number of rootfs2>
//
// Says what is wrong and ends with 9, or says nothing and ends with 0. Ends with
// anything else when it could not find out: that is no reason to say that bank 2
// is broken.
//
// It reads the chip itself, not through our UBI, and puts the two volumes
// together by the headers on the flash, as U-Boot does at the next start. What
// our UBI has seen wrong when the router started is no news about bank 2. And
// what is wrong has to be so in two looks, each from the start.
//
// boot2 is a FIT with check sums of its own for every part. U-Boot compares them
// too, and when one is wrong it stops for good. rootfs2 is a squashfs, which has
// none. But the flash says when it cannot repair a page, and a lost one reads as
// nothing but 0xff, which no page inside the stock firmware does (2026-12-28).
'use strict';

import { open, readfile } from 'fs';
import * as digest from 'digest';

const BOOT = +ARGV[0], ROOT = +ARGV[1];
const NAME = { [BOOT]: 'boot2', [ROOT]: 'rootfs2' };
const PART = 'mtd' + trim(readfile('/sys/class/ubi/ubi0/mtd_num'));
const SIZE = +readfile(`/sys/class/mtd/${PART}/size`);
const BLOCK = 0x20000, PAGE = 2048, LEB = BLOCK - 2 * PAGE;

let f, why, lies;

/* procd empties /dev for a moment while the router starts */
for (let n = 0; n < 5 && !(f = open(`/dev/${PART}ro`, 'r')); n++)
	system('sleep 1');

function broken(what) {
	why = what;
	die(what);
}

const be32 = (d, at) => ord(d, at) * 0x1000000 + ord(d, at + 1) * 0x10000 + ord(d, at + 2) * 0x100 + ord(d, at + 3);
const hex = (d) => join('', map(split(d, ''), (c) => sprintf('%02x', ord(c))));
const words = (len) => (len + 3) & ~3;
const none = (len) => {
	let d = '\xff';

	while (length(d) < len)
		d += d;
	return substr(d, 0, len);
};
const EMPTY = none(PAGE);

/* The C library reads 1 KiB ahead. This way it does so for the last byte that is
   wanted first, and never reaches into the next block: an error there is not ours */
function get(at, len) {
	const ahead = len > 1024 ? 1023 : len - 1;

	f.seek(at);
	return (f.read(len - ahead) ?? '') + (f.read(ahead) ?? '');
}

function crc_ok(head) {
	let c = 0xffffffff;

	for (let i = 0; i < 60; i++) {
		c ^= ord(head, i);
		for (let bit = 0; bit < 8; bit++)
			c = (c >> 1) ^ (c & 1 ? 0xedb88320 : 0);
	}
	return c == be32(head, 60);
}

/* Where the blocks of the two volumes lie, by their headers. Of two that say they
   are the same block the one that was written last counts */
function look() {
	const found = { [BOOT]: {}, [ROOT]: {} };

	for (let at = 0; at < SIZE; at += BLOCK) {
		const head = get(at + PAGE, 64);
		const its = substr(head, 0, 4) == 'UBI!' ? found[be32(head, 8)] : null;
		const n = be32(head, 12), num = be32(head, 40) * 0x100000000 + be32(head, 44);

		/* U-Boot takes a block for free when its first header is empty */
		if (its && crc_ok(head) && !(its[n]?.num > num) && get(at, 64) != none(64))
			its[n] = { at, num };
	}
	return found;
}

const failures = () => +readfile(`/sys/class/mtd/${PART}/ecc_failures`);

function block(vol, n) {
	const at = lies[vol][n]?.at, before = failures();

	if (at == null)
		broken(`block ${n} of ${NAME[vol]} is lost`);

	const d = get(at + 2 * PAGE, LEB);

	if (length(d) != LEB || failures() != before)
		broken(`block ${n} of ${NAME[vol]} cannot be read (block ${at / BLOCK} of the flash)`);
	return d;
}

function text(d, at) {
	let end = at;

	while (ord(d, end) > 0)
		end++;
	return substr(d, at, end - at);
}

function check_boot() {
	let d = block(BOOT, 0), at = be32(d, 8);
	const size = be32(d, 4), names = be32(d, 12);
	const parts = {}, path = [];

	if (be32(d, 0) != 0xd00dfeed || size < 1000 || size > 16 * 1024 * 1024)
		broken('boot2 does not begin with a kernel image');
	for (let n = 1; n * LEB < size; n++)
		d += block(BOOT, n);

	/* once around for each entry, until the outermost part is closed */
	for (;;) {
		if (at + 4 > size)
			broken('the list of the parts of boot2 is damaged');

		const what = be32(d, at);

		at += 4;
		if (what == 1) {
			const name = text(d, at);

			at += words(length(name) + 1);
			push(path, name);
			if (length(path) == 3 && path[1] == 'images')
				parts[name] = { sums: {} };
			else if (length(path) == 4 && path[1] == 'images' && match(name, /^hash/))
				parts[path[2]].sums[name] = {};
		}
		else if (what == 2) {
			pop(path);
			if (!length(path))
				break;
		}
		else if (what == 3) {
			const len = be32(d, at), name = text(d, names + be32(d, at + 4));
			const part = length(path) > 2 && path[1] == 'images' ? parts[path[2]] : null;

			at += 8;
			if (at + len > size)
				broken('the list of the parts of boot2 is damaged');
			if (length(path) == 3 && part && name == 'data')
				part.at = at, part.len = len;
			else if (length(path) == 4 && part?.sums?.[path[3]])
				part.sums[path[3]][name] = substr(d, at, len);
			at += words(len);
		}
		else if (what != 4) {
			broken('the list of the parts of boot2 is damaged');
		}
	}

	if (!length(parts))
		broken('boot2 has no parts');

	for (let name, part in parts) {
		if (part.at == null)
			broken(`the part ${name} of boot2 is missing`);
		for (let k, sum in part.sums) {
			/* not crc32, which takes long here. Every part has a better one, too */
			const algo = rtrim(sum.algo ?? '', '\0');
			const now = algo in [ 'md5', 'sha1', 'sha256' ] ? digest[algo](substr(d, part.at, part.len)) : null;

			if (now && now != hex(sum.value ?? ''))
				broken(`the part ${name} of boot2 does not have its check sum any more`);
		}
	}
}

function check_root() {
	let used = 1;

	for (let n = 0; n * LEB < used; n++) {
		const d = block(ROOT, n);

		if (n == 0) {
			if (substr(d, 0, 4) != 'hsqs')
				broken('rootfs2 does not begin with a squashfs');
			/* its size: 8 bytes, the lowest first */
			used = ord(d, 40) + ord(d, 41) * 0x100 + ord(d, 42) * 0x10000 + ord(d, 43) * 0x1000000;
		}
		for (let at = 0; at < LEB && n * LEB + at < used; at += PAGE)
			if (substr(d, at, PAGE) == EMPTY)
				broken(`a page of block ${n} of rootfs2 is lost (block ${lies[ROOT][n].at / BLOCK} of the flash)`);
	}
}

for (let check in [ check_boot, check_root ]) {
	for (let again = false; ; again = true) {
		why = null;
		lies ??= look();
		try {
			check();
			break;
		}
		catch (e) {
			if (!why)
				die(e.message);
		}
		if (again) {
			print(why, '\n');
			exit(9);
		}
		lies = null;
	}
}
