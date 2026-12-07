const { chromium } = require('playwright');
const fs = require('fs'), path = require('path');
const dir = process.argv[2];
(async () => {
  const b = await chromium.launch();
  const p = await b.newPage({ viewport: { width: 1300, height: 900 } });
  await p.route(/^https?:/, r => r.abort());
  for (const f of fs.readdirSync(dir).filter(f => f.endsWith('.dc.html')).sort()) {
    await p.goto('file://' + path.join(dir, f));
    const r = await p.evaluate(() => {
      const root = document.querySelector('x-dc > div') || document.querySelector('x-dc div');
      const R = root.getBoundingClientRect();
      let maxB = 0, maxR = 0, worst = '';
      for (const el of root.querySelectorAll('*')) {
        const e = el.getBoundingClientRect();
        if (!e.width || !e.height) continue;
        // skip things inside a clipping ancestor that is itself inside the root
        const ob = e.bottom - R.bottom, orr = e.right - R.right;
        if (ob > maxB) { maxB = ob; worst = (el.innerText || el.tagName).trim().slice(0, 60); }
        if (orr > maxR) maxR = orr;
      }
      return { w: R.width, h: R.height, over: Math.round(maxB), right: Math.round(maxR), worst };
    });
    if (r.over > 1 || r.right > 1) console.log(f, JSON.stringify(r));
  }
  console.log('done');
  await b.close();
})();
