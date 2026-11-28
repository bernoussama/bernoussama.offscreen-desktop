#!/usr/bin/env node
// Zero-dependency CDP + wlr-randr + grim controller for a real browser inside an
// isolated labwc headless session (desktop.sh --maximize). Captures full pages
// with the live browser address bar visible and zero scrollbar.
import fs from 'node:fs';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { execFileSync, spawn } from 'node:child_process';
import { pathToFileURL } from 'node:url';

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

export function resolveBrowserBinary(override = process.env.OFFSCREEN_BROWSER_BIN) {
	if (override) {
		if (fs.existsSync(override)) return override;
		throw new Error(`Browser binary not found: ${override}`);
	}
	// Prefer raw ELF binaries to bypass /usr/bin/chromium's ~/.config/chromium-flags.conf
	// (--enable-unsafe-webgpu causes an unsupported-flag infobar in screenshots).
	for (const p of ['/usr/lib/chromium/chromium', '/opt/google/chrome/chrome']) {
		if (fs.existsSync(p)) return p;
	}
	for (const cmd of ['google-chrome-stable', 'chromium']) {
		try {
			const out = execFileSync('which', [cmd], { encoding: 'utf8' }).trim();
			if (out) return out;
		} catch {}
	}
	throw new Error('Neither Chromium nor Google Chrome is installed');
}

function getFreePort() {
	return new Promise((resolve, reject) => {
		const s = net.createServer();
		s.listen(0, '127.0.0.1', () => {
			const { port } = s.address();
			s.close(() => resolve(port));
		});
		s.on('error', reject);
	});
}

function resizeOutput(w, h) {
	execFileSync('wlr-randr', ['--output', 'HEADLESS-1', '--custom-mode', `${w}x${h}`]);
}

function getOutputWidth() {
	const raw = execFileSync('wlr-randr', ['--json'], { encoding: 'utf8' });
	const out = JSON.parse(raw).find((o) => o.name === 'HEADLESS-1') || JSON.parse(raw)[0];
	const cur = out?.modes?.find((m) => m.current) || out?.modes?.[0];
	return cur?.width ?? 1220;
}

export async function connectBrowser(opts = {}) {
	if (!process.env.WAYLAND_DISPLAY) {
		throw new Error('WAYLAND_DISPLAY missing — run inside desktop.sh run --maximize -- ...');
	}
	const defaultW = Number(opts.width ?? process.env.OFFSCREEN_WIDTH ?? 1220);
	const defaultMaxH = Number(opts.maxHeight ?? process.env.OFFSCREEN_MAX_HEIGHT ?? 1700);
	const browserBin = resolveBrowserBinary(opts.browser);
	const port = await getFreePort();
	const profile = fs.mkdtempSync(path.join('/tmp', 'omarchy-desktop-chrome-'));

	const child = spawn(
		browserBin,
		[
			'--ozone-platform=wayland',
			'--ozone-platform-hint=wayland',
			`--remote-debugging-port=${port}`,
			`--user-data-dir=${profile}`,
			'--no-first-run',
			'--no-default-browser-check',
			'--disable-features=Translate,OptimizationHints',
			'--disable-sync',
			'--disable-extensions',
			'--password-store=basic',
			'--new-window',
			`--window-size=${defaultW},950`,
			'about:blank',
		],
		{
			env: { ...process.env, TMPDIR: '/tmp' },
			stdio: 'ignore',
		},
	);

	let ready = false;
	for (let i = 0; i < 60; i++) {
		if (child.exitCode !== null) {
			fs.rmSync(profile, { recursive: true, force: true });
			throw new Error(`Browser exited early with code ${child.exitCode}`);
		}
		try {
			const res = await fetch(`http://127.0.0.1:${port}/json/version`);
			if (res.ok) {
				ready = true;
				break;
			}
		} catch {}
		await sleep(200);
	}
	if (!ready) {
		child.kill('SIGKILL');
		fs.rmSync(profile, { recursive: true, force: true });
		throw new Error(`Browser DevTools port ${port} did not open`);
	}

	let target;
	for (let i = 0; i < 20; i++) {
		const targets = await (await fetch(`http://127.0.0.1:${port}/json`)).json();
		target = targets.find((t) => t.type === 'page');
		if (target) break;
		await sleep(150);
	}
	if (!target) {
		child.kill('SIGKILL');
		fs.rmSync(profile, { recursive: true, force: true });
		throw new Error('No page target found in browser DevTools');
	}

	const ws = new WebSocket(target.webSocketDebuggerUrl);
	await new Promise((res, rej) => {
		ws.onopen = res;
		ws.onerror = () => rej(new Error(`CDP WebSocket connection failed on port ${port}`));
	});

	let nextId = 0;
	const calls = new Map();
	const events = [];
	ws.onmessage = (ev) => {
		const msg = JSON.parse(typeof ev.data === 'string' ? ev.data : ev.data.toString());
		if (msg.id !== undefined) {
			const call = calls.get(msg.id);
			if (!call) return;
			calls.delete(msg.id);
			msg.error ? call.reject(new Error(msg.error.message)) : call.resolve(msg.result);
			return;
		}
		const idx = events.findIndex((w) => w.method === msg.method);
		if (idx >= 0) {
			const { resolve, timer } = events.splice(idx, 1)[0];
			clearTimeout(timer);
			resolve(msg.params);
		}
	};

	const send = (method, params = {}) =>
		new Promise((resolve, reject) => {
			const id = ++nextId;
			calls.set(id, { resolve, reject });
			ws.send(JSON.stringify({ id, method, params }));
		});

	const nextEvent = (method, timeoutMs = 90000) =>
		new Promise((resolve, reject) => {
			const waiter = { method, resolve };
			waiter.timer = setTimeout(() => {
				const idx = events.indexOf(waiter);
				if (idx >= 0) events.splice(idx, 1);
				reject(new Error(`Timeout waiting for ${method}`));
			}, timeoutMs);
			events.push(waiter);
		});

	await send('Page.enable');
	await send('Runtime.enable');

	const evaluate = async (expression) => {
		const { result, exceptionDetails } = await send('Runtime.evaluate', {
			expression,
			returnByValue: true,
			awaitPromise: true,
		});
		if (exceptionDetails) {
			throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text);
		}
		return result.value;
	};

	const currentUrl = () => evaluate('location.href');

	const goto = async (url, { waitMs = 300 } = {}) => {
		const loaded = nextEvent('Page.loadEventFired');
		await send('Page.navigate', { url });
		await loaded;
		if (waitMs > 0) await sleep(waitMs);
	};

	const click = async (selector, { waitForLoad = true, waitMs = 300 } = {}) => {
		const loaded = waitForLoad ? nextEvent('Page.loadEventFired') : null;
		const found = await evaluate(
			`(() => { const el = document.querySelector(${JSON.stringify(selector)}); if (!el) return false; el.click(); return true; })()`,
		);
		if (!found) throw new Error(`Element not found: ${selector} at ${await currentUrl()}`);
		if (loaded) await loaded;
		if (waitMs > 0) await sleep(waitMs);
	};

	const submit = async (formSelector, values = {}, { waitForLoad = true, waitMs = 300 } = {}) => {
		const loaded = waitForLoad ? nextEvent('Page.loadEventFired') : null;
		const err = await evaluate(`(() => {
			const form = document.querySelector(${JSON.stringify(formSelector)});
			if (!form) return 'Form not found';
			for (const [name, value] of Object.entries(${JSON.stringify(values)})) {
				const field = form.elements[name];
				if (!field) return 'Field not found: ' + name;
				if (field.type === 'checkbox') field.checked = Boolean(value);
				else field.value = String(value);
			}
			if (!form.checkValidity()) return 'Form validation failed';
			form.requestSubmit(form.querySelector('button[type="submit"], button:not([type]), input[type="submit"]'));
			return null;
		})()`);
		if (err) throw new Error(`${err} (${formSelector}) at ${await currentUrl()}`);
		if (loaded) await loaded;
		if (waitMs > 0) await sleep(waitMs);
	};

	const waitForText = async (needle, timeoutMs = 15000) => {
		const deadline = Date.now() + timeoutMs;
		while (Date.now() < deadline) {
			const ok = await evaluate(`document.body && document.body.innerText.includes(${JSON.stringify(needle)})`);
			if (ok) return;
			await sleep(150);
		}
		throw new Error(`Timed out waiting for text: ${needle}`);
	};

	const shot = async (outPath, shotOpts = {}) => {
		const width = Number(shotOpts.width ?? defaultW);
		const maxHeight = Number(shotOpts.maxHeight ?? defaultMaxH);
		const padBottom = Number(shotOpts.padBottom ?? 32);
		const settleMs = Number(shotOpts.settleMs ?? 450);
		const contentSelector = shotOpts.contentSelector ?? '.page, main, #app, #root';

		await evaluate('window.scrollTo(0, 0)');
		const curW = getOutputWidth();
		const m = await evaluate(`(() => {
			const sel = ${JSON.stringify(contentSelector)};
			const target = sel ? document.querySelector(sel) : null;
			let contentBottom = target ? target.getBoundingClientRect().bottom : 0;
			if (!contentBottom && document.body) {
				for (const el of document.body.children) {
					const st = getComputedStyle(el);
					if (st.display === 'none' || st.position === 'fixed') continue;
					const r = el.getBoundingClientRect();
					if (r.height > 0) contentBottom = Math.max(contentBottom, r.bottom);
				}
				if (!contentBottom) contentBottom = document.body.getBoundingClientRect().bottom;
			}
			const chromeCss = Math.max(60, window.outerHeight - window.innerHeight);
			return { outerW: window.outerWidth, chromeCss, contentBottom: contentBottom || 500 };
		})()`);

		let scale = curW / Math.max(1, m.outerW);
		let winH = Math.min(maxHeight, Math.max(460, Math.ceil((m.chromeCss + m.contentBottom + padBottom) * scale)));
		resizeOutput(width, winH);
		await sleep(settleMs);

		const m2 = await evaluate(`(() => ({
			outerW: window.outerWidth,
			overflowCss: Math.max(0, document.documentElement.scrollHeight - window.innerHeight),
		}))()`);
		if (m2.overflowCss > 0) {
			scale = getOutputWidth() / Math.max(1, m2.outerW);
			winH = Math.min(maxHeight, winH + Math.ceil(m2.overflowCss * scale) + 8);
			resizeOutput(width, winH);
			await sleep(300);
		}
		await evaluate('window.scrollTo(0, 0)');

		fs.mkdirSync(path.dirname(outPath), { recursive: true });
		execFileSync('grim', [outPath]);
		const url = await currentUrl();
		return { path: outPath, width, height: winH, url };
	};

	const close = async () => {
		try {
			ws.close();
		} catch {}
		if (child.exitCode === null && child.signalCode === null) {
			const exited = new Promise((r) => child.once('exit', r));
			child.kill('SIGTERM');
			await Promise.race([exited, sleep(1500)]);
			if (child.exitCode === null && child.signalCode === null) child.kill('SIGKILL');
		}
		fs.rmSync(profile, { recursive: true, force: true });
	};

	return { send, evaluate, goto, click, submit, waitForText, currentUrl, shot, close };
}

async function runCli() {
	const args = process.argv.slice(2);
	if (args.length < 2 || args.includes('-h') || args.includes('--help')) {
		console.error('Usage: browser-cdp.mjs <url> <out.png> [--width 1220] [--max-height 1700] [--wait-ms 500] [--selector <css>] [--js <expr>]');
		process.exit(2);
	}
	const url = args[0];
	const outPath = args[1];
	let width;
	let maxHeight;
	let waitMs = 500;
	let contentSelector;
	let jsExpr;

	for (let i = 2; i < args.length; i++) {
		const k = args[i];
		if (k === '--width') width = Number(args[++i]);
		else if (k === '--max-height') maxHeight = Number(args[++i]);
		else if (k === '--wait-ms') waitMs = Number(args[++i]);
		else if (k === '--selector') contentSelector = args[++i];
		else if (k === '--js') jsExpr = args[++i];
		else throw new Error(`Unknown option: ${k}`);
	}

	const browser = await connectBrowser({ width, maxHeight });
	try {
		await browser.goto(url, { waitMs });
		if (jsExpr) {
			await browser.evaluate(jsExpr);
			await sleep(250);
		}
		const res = await browser.shot(outPath, { width, maxHeight, contentSelector });
		console.log(`SHOT  ${res.path}  ${res.width}x${res.height}  ${res.url}`);
	} finally {
		await browser.close();
	}
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
	runCli().catch((err) => {
		console.error(err.message || err);
		process.exit(1);
	});
}
