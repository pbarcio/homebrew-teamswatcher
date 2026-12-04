// Renders each drawing in screens.html to docs/images/<id>.png for the README.
// Run from the repository root: node tools/screenshots/render.js
const path = require('path');
const { chromium } = require('playwright');

(async () => {
  const root = path.resolve(__dirname, '..', '..');
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 1300, height: 900 }, deviceScaleFactor: 2 });
  await page.goto('file://' + path.join(__dirname, 'screens.html'));
  await page.evaluate(() => document.fonts.ready);
  for (const id of ['meetings', 'transcript', 'live', 'followup', 'settings', 'menu']) {
    await page.locator('#' + id).screenshot({ path: path.join(root, 'docs', 'images', id + '.png') });
    console.log('docs/images/' + id + '.png');
  }
  await browser.close();
})();
