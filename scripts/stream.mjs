#!/usr/bin/env node
// On-demand JPEG frame streamer for an isolated headless offscreen desktop.
// Captures frames via grim ONLY while active, deduplicates identical frames via SHA-1,
// alternates atomic A/B frame files on /tmp (tmpfs) for flicker-free QML updates,
// and emits NDJSON events on stdout.
import { execFile } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import { promisify } from 'node:util';

const execFileAsync = promisify(execFile);

function parseArgs(argv) {
	const out = { session: 'default', fps: 5, scale: 0.65, quality: 80 };
	for (let i = 0; i < argv.length; i++) {
		const a = argv[i];
		if (a === '--session' && i + 1 < argv.length) out.session = argv[++i];
		else if (a === '--fps' && i + 1 < argv.length) out.fps = Number(argv[++i]);
		else if (a === '--scale' && i + 1 < argv.length) out.scale = Number(argv[++i]);
		else if (a === '--quality' && i + 1 < argv.length) out.quality = Number(argv[++i]);
	}
	if (!Number.isFinite(out.fps)) out.fps = 5;
	if (!Number.isFinite(out.scale)) out.scale = 0.65;
	if (!Number.isFinite(out.quality)) out.quality = 80;
	out.fps = Math.max(1, Math.min(15, Math.round(out.fps)));
	out.scale = Math.max(0.25, Math.min(1.0, out.scale));
	out.quality = Math.max(40, Math.min(95, Math.round(out.quality)));
	return out;
}

function validateSessionDir(sessionName) {
	if (!/^[A-Za-z0-9._-]{1,64}$/.test(sessionName)) {
		throw new Error(`Invalid session name: ${sessionName}`);
	}
	const user = process.env.USER || os.userInfo().username;
	const sdir = `/tmp/omarchy-desktop-${user}-${sessionName}`;
	const st = fs.lstatSync(sdir);
	if (!st.isDirectory() || st.isSymbolicLink() || st.uid !== process.getuid()) {
		throw new Error(`Invalid or unowned session directory: ${sdir}`);
	}
	return sdir;
}

function readWaylandDisplay(sdir) {
	const envPath = `${sdir}/env.sh`;
	const st = fs.lstatSync(envPath);
	if (!st.isFile() || st.isSymbolicLink() || st.uid !== process.getuid()) {
		throw new Error('Invalid env.sh');
	}
	const raw = fs.readFileSync(envPath, 'utf8');
	for (const line of raw.split(/\r?\n/)) {
		const stripped = line.startsWith('export ') ? line.slice(7) : line;
		const eq = stripped.indexOf('=');
		if (eq <= 0) continue;
		const k = stripped.slice(0, eq).trim();
		if (k !== 'WAYLAND_DISPLAY') continue;
		let v = stripped.slice(eq + 1).trim();
		if (v.length >= 2 && ((v.startsWith("'") && v.endsWith("'")) || (v.startsWith('"') && v.endsWith('"')))) {
			v = v.slice(1, -1);
		}
		if (/^[A-Za-z0-9._-]+$/.test(v)) return v;
	}
	throw new Error('WAYLAND_DISPLAY missing in env.sh');
}

function readPid(filePath) {
	try {
		const st = fs.lstatSync(filePath);
		if (!st.isFile() || st.isSymbolicLink()) return 0;
		const n = Number(fs.readFileSync(filePath, 'utf8').trim());
		return Number.isInteger(n) && n > 1 ? n : 0;
	} catch {
		return 0;
	}
}

function isPidAlive(pid) {
	if (!pid || pid <= 1) return false;
	try {
		process.kill(pid, 0);
		return true;
	} catch {
		return false;
	}
}

const opts = parseArgs(process.argv.slice(2));
const sdir = validateSessionDir(opts.session);
const waylandDisplay = readWaylandDisplay(sdir);
const labwcPid = readPid(`${sdir}/labwc.pid`);

const frameFiles = [
	`/tmp/omarchy-offscreen-view-${process.pid}-a.jpg`,
	`/tmp/omarchy-offscreen-view-${process.pid}-b.jpg`,
];
const tmpFiles = [
	`/tmp/omarchy-offscreen-view-${process.pid}-a.tmp.jpg`,
	`/tmp/omarchy-offscreen-view-${process.pid}-b.tmp.jpg`,
];

let running = true;

function cleanup() {
	running = false;
	for (const p of [...frameFiles, ...tmpFiles]) {
		try {
			fs.unlinkSync(p);
		} catch {}
	}
}

process.on('SIGTERM', () => {
	cleanup();
	process.exit(0);
});
process.on('SIGINT', () => {
	cleanup();
	process.exit(0);
});
process.on('SIGHUP', () => {
	cleanup();
	process.exit(0);
});
process.on('exit', cleanup);

function emit(obj) {
	process.stdout.write(`${JSON.stringify(obj)}\n`);
}

const grimEnv = { ...process.env };
delete grimEnv.HYPRLAND_INSTANCE_SIGNATURE;
delete grimEnv.SWAYSOCK;
delete grimEnv.I3SOCK;
delete grimEnv.DISPLAY;
grimEnv.WAYLAND_DISPLAY = waylandDisplay;

const intervalMs = Math.round(1000 / opts.fps);
let lastHash = '';
let slot = 1; // first frame transitions to 0
let seq = 0;
let lastEmitMs = 0;

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

while (running) {
	const t0 = Date.now();
	try {
		const { stdout } = await execFileAsync(
			'grim',
			['-c', '-t', 'jpeg', '-q', String(opts.quality), '-s', String(opts.scale), '-'],
			{ env: grimEnv, encoding: 'buffer', maxBuffer: 10 * 1024 * 1024, timeout: 2500 },
		);
		if (!running) break;

		const elapsed = Date.now() - t0;
		const hash = crypto.createHash('sha1').update(stdout).digest('hex');

		if (hash !== lastHash && stdout.length > 0) {
			lastHash = hash;
			slot = slot === 0 ? 1 : 0;
			seq += 1;
			const tmpPath = tmpFiles[slot];
			const targetPath = frameFiles[slot];
			fs.writeFileSync(tmpPath, stdout, { mode: 0o600 });
			fs.renameSync(tmpPath, targetPath);
			lastEmitMs = Date.now();
			emit({
				type: 'frame',
				slot,
				seq,
				path: targetPath,
				bytes: stdout.length,
				ms: elapsed,
			});
		} else if (Date.now() - lastEmitMs >= 2000) {
			lastEmitMs = Date.now();
			emit({ type: 'heartbeat', ms: elapsed });
		}
	} catch (err) {
		if (!running) break;
		if (!isPidAlive(labwcPid)) {
			emit({ type: 'ended' });
			break;
		}
		const msg = String(err?.message || 'grim capture failed')
			.replace(/[<>&\r\n\t\u0000-\u001f]/g, ' ')
			.slice(0, 140);
		emit({ type: 'error', message: msg });
		await sleep(400);
		continue;
	}

	const spent = Date.now() - t0;
	const wait = Math.max(15, intervalMs - spent);
	await sleep(wait);
}
