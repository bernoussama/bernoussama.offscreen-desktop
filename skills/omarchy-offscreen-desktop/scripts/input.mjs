#!/usr/bin/env node
// Minimal zero-dependency RFB 3.8 client for isolated mouse & keyboard injection
// over wayvnc. Drives only the private headless labwc seat; never touches the host.
import { execFileSync } from 'node:child_process';
import net from 'node:net';

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

const KEYSYMS = {
	backspace: 0xff08,
	tab: 0xff09,
	return: 0xff0d,
	enter: 0xff0d,
	escape: 0xff1b,
	esc: 0xff1b,
	delete: 0xffff,
	del: 0xffff,
	insert: 0xff63,
	home: 0xff50,
	end: 0xff57,
	pageup: 0xff55,
	page_up: 0xff55,
	prior: 0xff55,
	pagedown: 0xff56,
	page_down: 0xff56,
	next: 0xff56,
	left: 0xff51,
	up: 0xff52,
	right: 0xff53,
	down: 0xff54,
	space: 0x0020,
	shift: 0xffe1,
	shift_l: 0xffe1,
	shift_r: 0xffe2,
	ctrl: 0xffe3,
	control: 0xffe3,
	control_l: 0xffe3,
	control_r: 0xffe4,
	alt: 0xffe9,
	alt_l: 0xffe9,
	alt_r: 0xffea,
	super: 0xffeb,
	super_l: 0xffeb,
	win: 0xffeb,
	meta: 0xffeb,
	logo: 0xffeb,
	f1: 0xffbe,
	f2: 0xffbf,
	f3: 0xffc0,
	f4: 0xffc1,
	f5: 0xffc2,
	f6: 0xffc3,
	f7: 0xffc4,
	f8: 0xffc5,
	f9: 0xffc6,
	f10: 0xffc7,
	f11: 0xffc8,
	f12: 0xffc9,
};

function resolveKeysym(name) {
	const lower = name.toLowerCase();
	if (KEYSYMS[lower] !== undefined) return KEYSYMS[lower];
	if (name.length === 1) {
		const cp = name.codePointAt(0);
		return cp <= 0xff ? cp : 0x01000000 | cp;
	}
	throw new Error(`Unknown key name: ${name}`);
}

function createByteReader(socket) {
	let buf = Buffer.alloc(0);
	let waiter = null;
	let ended = false;
	let err = null;

	const wake = () => {
		if (!waiter) return;
		const { n, resolve, reject } = waiter;
		if (err) {
			waiter = null;
			reject(err);
		} else if (buf.length >= n) {
			const out = buf.subarray(0, n);
			buf = buf.subarray(n);
			waiter = null;
			resolve(out);
		} else if (ended) {
			waiter = null;
			reject(new Error('Unexpected EOF from VNC server'));
		}
	};

	socket.on('data', (chunk) => {
		buf = Buffer.concat([buf, chunk]);
		wake();
	});
	socket.on('end', () => {
		ended = true;
		wake();
	});
	socket.on('error', (e) => {
		err = e;
		wake();
	});

	return (n) =>
		new Promise((resolve, reject) => {
			if (n === 0) return resolve(Buffer.alloc(0));
			if (err) return reject(err);
			if (buf.length >= n) {
				const out = buf.subarray(0, n);
				buf = buf.subarray(n);
				return resolve(out);
			}
			if (ended) return reject(new Error('Unexpected EOF from VNC server'));
			waiter = { n, resolve, reject };
		});
}

async function connectVnc(addr) {
	const socket = addr.startsWith('unix:')
		? net.createConnection({ path: addr.slice(5) })
		: (() => {
				const idx = addr.lastIndexOf(':');
				const host = addr.slice(0, idx) || '127.0.0.1';
				const port = Number(addr.slice(idx + 1));
				return net.createConnection({ host, port });
			})();

	await new Promise((resolve, reject) => {
		socket.once('connect', resolve);
		socket.once('error', reject);
	});

	const readExact = createByteReader(socket);

	const version = (await readExact(12)).toString('ascii');
	if (!version.startsWith('RFB ')) {
		throw new Error(`Invalid VNC greeting: ${version}`);
	}
	socket.write('RFB 003.008\n');

	const numSec = (await readExact(1))[0];
	if (numSec === 0) {
		const len = (await readExact(4)).readUInt32BE(0);
		const msg = (await readExact(len)).toString('utf8');
		throw new Error(`VNC handshake failed: ${msg}`);
	}
	const secTypes = await readExact(numSec);
	if (!secTypes.includes(1)) {
		throw new Error(`VNC server did not offer SecurityType None (offered: ${[...secTypes].join(',')})`);
	}
	socket.write(Buffer.from([1]));

	const secResult = (await readExact(4)).readUInt32BE(0);
	if (secResult !== 0) {
		throw new Error(`VNC security rejected (code ${secResult})`);
	}

	socket.write(Buffer.from([1])); // ClientInit: shared-flag = 1

	const serverInit = await readExact(24);
	const fbWidth = serverInit.readUInt16BE(0);
	const fbHeight = serverInit.readUInt16BE(2);
	const nameLen = serverInit.readUInt32BE(20);
	await readExact(nameLen);

	const pointer = (mask, x, y) => {
		const cx = Math.max(0, Math.min(fbWidth - 1, Math.round(x)));
		const cy = Math.max(0, Math.min(fbHeight - 1, Math.round(y)));
		const pkt = Buffer.alloc(6);
		pkt[0] = 5; // PointerEvent
		pkt[1] = mask & 0xff;
		pkt.writeUInt16BE(cx, 2);
		pkt.writeUInt16BE(cy, 4);
		socket.write(pkt);
	};

	const key = (down, keysym) => {
		const pkt = Buffer.alloc(8);
		pkt[0] = 4; // KeyEvent
		pkt[1] = down ? 1 : 0;
		pkt.writeUInt32BE(keysym >>> 0, 4);
		socket.write(pkt);
	};

	const warmupKeyboard = async () => {
		// Force wayvnc to initialize its persistent virtual keyboard before the first real key.
		key(true, KEYSYMS.shift_l);
		await sleep(10);
		key(false, KEYSYMS.shift_l);
		await sleep(60);
	};

	const close = async () => {
		await sleep(60);
		socket.end();
	};

	return { fbWidth, fbHeight, pointer, key, warmupKeyboard, close };
}

async function sendHotkey(vnc, syms) {
	for (let i = 0; i < syms.length - 1; i++) {
		vnc.key(true, syms[i]);
		await sleep(10);
	}
	const target = syms[syms.length - 1];
	vnc.key(true, target);
	await sleep(15);
	vnc.key(false, target);
	await sleep(10);
	for (let i = syms.length - 2; i >= 0; i--) {
		vnc.key(false, syms[i]);
		await sleep(10);
	}
}

async function pasteUnicodeChunk(vnc, chunk) {
	// Paste non-ASCII Unicode text via the session clipboard + RFB Ctrl+V.
	// Ignore stdout/stderr so wl-copy's forked selection daemon does not block execFileSync.
	execFileSync('wl-copy', ['--'], { input: chunk, stdio: ['pipe', 'ignore', 'ignore'] });
	await sleep(30);
	await sendHotkey(vnc, [KEYSYMS.control_l, 0x76]);
	await sleep(40);
}

const args = process.argv.slice(2);
const addr = process.env.OFFSCREEN_VNC_ADDR;
if (!addr || args.length < 1) {
	console.error(
		'Usage: OFFSCREEN_VNC_ADDR=<unix:...|host:port> input.mjs <move|click|dblclick|rightclick|middleclick|drag|scroll|type|key|hotkey> ...',
	);
	process.exit(2);
}

const action = args[0];
const rest = args.slice(1);

let vnc = await connectVnc(addr);
try {
	const doClick = async (x, y, mask = 1) => {
		vnc.pointer(0, x, y);
		await sleep(20);
		vnc.pointer(mask, x, y);
		await sleep(35);
		vnc.pointer(0, x, y);
	};

	if (action === 'move') {
		vnc.pointer(0, Number(rest[0]), Number(rest[1]));
	} else if (action === 'click') {
		await doClick(Number(rest[0]), Number(rest[1]), 1);
	} else if (action === 'middleclick') {
		await doClick(Number(rest[0]), Number(rest[1]), 2);
	} else if (action === 'rightclick') {
		await doClick(Number(rest[0]), Number(rest[1]), 4);
	} else if (action === 'dblclick') {
		const x = Number(rest[0]);
		const y = Number(rest[1]);
		await doClick(x, y, 1);
		await sleep(50);
		await doClick(x, y, 1);
	} else if (action === 'drag') {
		const x1 = Number(rest[0]);
		const y1 = Number(rest[1]);
		const x2 = Number(rest[2]);
		const y2 = Number(rest[3]);
		let steps = 12;
		const si = rest.indexOf('--steps');
		if (si >= 0) steps = Math.max(2, Number(rest[si + 1]));
		vnc.pointer(0, x1, y1);
		await sleep(20);
		vnc.pointer(1, x1, y1);
		await sleep(25);
		for (let i = 1; i <= steps; i++) {
			const t = i / steps;
			vnc.pointer(1, x1 + (x2 - x1) * t, y1 + (y2 - y1) * t);
			await sleep(15);
		}
		vnc.pointer(0, x2, y2);
	} else if (action === 'scroll') {
		const x = Number(rest[0]);
		const y = Number(rest[1]);
		const dir = (rest[2] || 'down').toLowerCase();
		let ticks = 3;
		const ti = rest.indexOf('--ticks');
		if (ti >= 0) ticks = Math.max(1, Number(rest[ti + 1]));
		const bit = { up: 8, down: 16, left: 32, right: 64 }[dir];
		if (!bit) throw new Error(`Invalid scroll direction: ${dir}`);
		vnc.pointer(0, x, y);
		await sleep(20);
		for (let i = 0; i < ticks; i++) {
			vnc.pointer(bit, x, y);
			await sleep(20);
			vnc.pointer(0, x, y);
			await sleep(20);
		}
	} else if (action === 'type') {
		const text = rest[0] ?? '';
		// Send printable ASCII over RFB and paste non-ASCII Unicode runs via wl-copy + RFB Ctrl+V.
		const chars = [...text];
		let i = 0;
		await vnc.warmupKeyboard();
		while (i < chars.length) {
			const cp0 = chars[i].codePointAt(0);
			const isAscii = chars[i] === '\n' || chars[i] === '\t' || (cp0 >= 0x20 && cp0 <= 0x7e);
			if (isAscii) {
				const ch = chars[i++];
				const cp = ch.codePointAt(0);
				if (ch === '\n') {
					vnc.key(true, KEYSYMS.return);
					await sleep(8);
					vnc.key(false, KEYSYMS.return);
					await sleep(10);
				} else if (ch === '\t') {
					vnc.key(true, KEYSYMS.tab);
					await sleep(8);
					vnc.key(false, KEYSYMS.tab);
					await sleep(10);
				} else if (ch === '$') {
					vnc.key(true, KEYSYMS.shift_l);
					await sleep(8);
					vnc.key(true, 0x24);
					await sleep(8);
					vnc.key(false, 0x24);
					await sleep(8);
					vnc.key(false, KEYSYMS.shift_l);
					await sleep(10);
				} else {
					vnc.key(true, cp);
					await sleep(6);
					vnc.key(false, cp);
					await sleep(8);
				}
			} else {
				let chunk = '';
				while (i < chars.length) {
					const cp = chars[i].codePointAt(0);
					if (chars[i] === '\n' || chars[i] === '\t' || (cp >= 0x20 && cp <= 0x7e)) break;
					chunk += chars[i++];
				}
				await pasteUnicodeChunk(vnc, chunk);
			}
		}
	} else if (action === 'key') {
		const sym = resolveKeysym(rest[0]);
		await vnc.warmupKeyboard();
		vnc.key(true, sym);
		await sleep(12);
		vnc.key(false, sym);
	} else if (action === 'hotkey') {
		const parts = (rest[0] || '').split('+').filter(Boolean);
		if (parts.length < 1) throw new Error('Empty hotkey');
		const syms = parts.map(resolveKeysym);
		await vnc.warmupKeyboard();
		await sendHotkey(vnc, syms);
	} else {
		throw new Error(`Unknown action: ${action}`);
	}
} finally {
	if (vnc) await vnc.close();
}
