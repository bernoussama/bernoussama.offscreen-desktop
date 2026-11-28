#!/usr/bin/env node
// Example multi-step browser flow inside `desktop.sh run --maximize --`:
//   ./scripts/desktop.sh run --maximize -- /usr/bin/node ./examples/browser-flow.mjs http://localhost:8080/SalleWeb /tmp/shots
import fs from 'node:fs';
import { connectBrowser } from '../scripts/browser-cdp.mjs';

const baseUrl = process.argv[2] ?? 'http://localhost:8080/SalleWeb';
const outDir = process.argv[3] ?? '/tmp/offscreen-shots';
fs.mkdirSync(outDir, { recursive: true });

const browser = await connectBrowser();
try {
	await browser.goto(`${baseUrl}/reservations`);
	await browser.submit('form[action="reservations"]', {
		enseignant: 'Pr. Alaoui',
		salle: '1',
		creneau: 'Lundi 08:30 - 10:30',
		protege: false,
	});
	await browser.waitForText('Réservation enregistrée.');
	console.log(await browser.shot(`${outDir}/step1.png`));
} finally {
	await browser.close();
}
