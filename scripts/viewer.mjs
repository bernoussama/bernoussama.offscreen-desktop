#!/usr/bin/env node
// Interactive VNC viewer launcher for an isolated offscreen desktop session.
// Bridges wayvnc's private Unix domain socket to an ephemeral 127.0.0.1 TCP port
// and opens remote-viewer (--shared --cursor=auto) on the host desktop.
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import net from 'node:net';
import os from 'node:os';

function parseArgs(argv) {
	const out = { session: 'default', bridgeOnly: false };
	for (let i = 0; i < argv.length; i++) {
		const a = argv[i];
		if (a === '--session' && i + 1 < argv.length) out.session = argv[++i];
		else if (a === '--bridge-only') out.bridgeOnly = true;
	}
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
	return { sdir, user };
}

function readVncAddr(sdir, user) {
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
		if (k !== 'OFFSCREEN_VNC_ADDR') continue;
		let v = stripped.slice(eq + 1).trim();
		if (v.length >= 2 && ((v.startsWith("'") && v.endsWith("'")) || (v.startsWith('"') && v.endsWith('"')))) {
			v = v.slice(1, -1);
		}
		const sockPattern = new RegExp(`^unix:/tmp/omarchy-desktop-${user.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}-[A-Za-z0-9._-]+/vnc\\.sock$`);
		if (sockPattern.test(v) || /^127\.0\.0\.1:[0-9]+$/.test(v)) {
			return v;
		}
	}
	throw new Error('OFFSCREEN_VNC_ADDR missing or invalid in env.sh');
}

function notify(title, body) {
	try {
		spawnSync('omarchy-notification-send', [title, body], { stdio: 'ignore' });
	} catch {}
}

const opts = parseArgs(process.argv.slice(2));
const { sdir, user } = validateSessionDir(opts.session);
const vncAddr = readVncAddr(sdir, user);

let bridgeServer = null;
let vncPort = 0;

if (vncAddr.startsWith('unix:')) {
	const sockPath = vncAddr.slice(5);
	const st = fs.lstatSync(sockPath);
	if (!st.isSocket() || st.uid !== process.getuid()) {
		throw new Error(`VNC socket missing or invalid: ${sockPath}`);
	}

	bridgeServer = net.createServer((client) => {
		const upstream = net.createConnection({ path: sockPath });
		client.pipe(upstream);
		upstream.pipe(client);
		const closeBoth = () => {
			client.destroy();
			upstream.destroy();
		};
		client.on('error', closeBoth);
		upstream.on('error', closeBoth);
		client.on('close', () => upstream.destroy());
		upstream.on('close', () => client.destroy());
	});

	await new Promise((resolve, reject) => {
		bridgeServer.once('error', reject);
		bridgeServer.listen(0, '127.0.0.1', resolve);
	});
	vncPort = bridgeServer.address().port;
} else {
	const parts = vncAddr.split(':');
	vncPort = Number(parts[1]);
}

function closeBridge() {
	if (bridgeServer) {
		try {
			bridgeServer.close();
		} catch {}
		bridgeServer = null;
	}
}

process.on('SIGTERM', () => {
	closeBridge();
	process.exit(0);
});
process.on('SIGINT', () => {
	closeBridge();
	process.exit(0);
});

if (opts.bridgeOnly) {
	process.stdout.write(`${JSON.stringify({ port: vncPort, target: vncAddr })}\n`);
} else {
	const viewerBin = '/usr/bin/remote-viewer';
	if (!fs.existsSync(viewerBin)) {
		const msg = 'Missing remote-viewer. Install with: sudo pacman -S --needed virt-viewer';
		console.error(msg);
		notify('Offscreen Desktop', msg);
		closeBridge();
		process.exit(1);
	}

	const child = spawn(
		viewerBin,
		['--shared', '--cursor=auto', '--title', `Offscreen Desktop · ${opts.session}`, `vnc://127.0.0.1:${vncPort}`],
		{ stdio: 'inherit' },
	);

	child.on('error', (err) => {
		notify('Offscreen Desktop', `Could not launch remote-viewer: ${err.message}`);
		closeBridge();
		process.exit(1);
	});

	child.on('exit', (code) => {
		closeBridge();
		process.exit(code ?? 0);
	});
}
