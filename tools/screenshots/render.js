// Renders each drawing in screens.html to docs/images/<id>.png for the README.
// Run from the repository root: node tools/screenshots/render.js
// Uses Playwright's own Chromium if it's installed, else Microsoft Edge or Google Chrome
// through playwright-core (NODE_PATH can point at a playwright-core install).
const path = require('path');
let pw;
try { pw = require('playwright'); } catch { pw = require('playwright-core'); }

(async () => {
  const root = path.resolve(__dirname, '..', '..');
  let browser;
  for (const opts of [{}, { channel: 'msedge' }, { channel: 'chrome' }]) {
    try { browser = await pw.chromium.launch(opts); break; } catch (e) { /* try the next one */ }
  }
  if (!browser) throw new Error('No browser: install Playwright, Microsoft Edge or Google Chrome.');
  const page = await browser.newPage({ viewport: { width: 1400, height: 900 }, deviceScaleFactor: 2 });
  await page.goto('file://' + path.join(__dirname, 'screens.html'));
  await page.evaluate(() => document.fonts.ready);
  for (const id of ['meetings', 'home', 'commitments', 'project', 'search', 'transcript', 'live', 'followup', 'settings', 'menu']) {
    await page.locator('#' + id).screenshot({ path: path.join(root, 'docs', 'images', id + '.png') });
    console.log('docs/images/' + id + '.png');
  }
  await browser.close();
})();
