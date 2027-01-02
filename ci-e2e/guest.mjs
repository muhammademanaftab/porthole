import playwright from 'playwright';
import readline from 'node:readline';

const [name, url, out] = process.argv.slice(2);
const options = name === 'chrome' ? { channel: 'chrome' } : {};
const browser = await playwright[name === 'chrome' ? 'chromium' : name].launch(options);
const context = await browser.newContext({ viewport: { width: 1200, height: 800 } });
if (process.env.LIGHT) await context.addInitScript(() => {
  const plain = JSON.stringify;
  JSON.stringify = (v, ...rest) => plain(v && v.t === 'open' ? { ...v, fps: 30, level: 1, bitrate: 4000 } : v, ...rest);
});
let page;
const notes = [];

async function open() {
  if (page) await page.close();
  page = await context.newPage();
  page.on('console', m => notes.push(m.text().slice(0, 200)));
  page.on('pageerror', e => notes.push('page error ' + e.message.slice(0, 200)));
  await page.goto(url, { timeout: 20000 });
}

const state = () => page.evaluate(() => {
  const v = document.getElementById('video'), o = document.getElementById('overlay');
  return { width: v.videoWidth, height: v.videoHeight, time: v.currentTime,
    overlay: o.classList.contains('on') ? document.getElementById('otitle').textContent + ' ' + document.getElementById('otext').textContent : '',
    toast: document.getElementById('toast').textContent, controlling: typeof controlling === 'undefined' ? null : controlling, notice: document.getElementById('notice').hidden ? '' : document.getElementById('notice').textContent,
    ask: document.getElementById('ask').style.display };
});

async function picture(seconds) {
  const end = Date.now() + seconds * 1000;
  let s = await state();
  while (Date.now() < end) {
    s = await state();
    if (s.width > 0 && !s.overlay) return { ok: true, ...s };
    await page.waitForTimeout(300);
  }
  return { ok: false, ...s };
}

async function spot(fx, fy) {
  return page.evaluate(([fx, fy]) => {
    const v = document.getElementById('video'), r = v.getBoundingClientRect();
    const k = Math.min(r.width / v.videoWidth, r.height / v.videoHeight), w = v.videoWidth * k, h = v.videoHeight * k;
    return { x: r.x + (r.width - w) / 2 + w * fx, y: r.y + (r.height - h) / 2 + h * fy };
  }, [fx, fy]);
}

const actions = {
  open: async () => { await open(); return picture(45); },
  picture: a => picture(a.seconds),
  state: () => state(),
  click: async a => { const p = await spot(a.x, a.y); await page.mouse.move(p.x, p.y, { steps: 4 }); await page.mouse.click(p.x, p.y, { button: a.button || 'left', delay: 60 }); return p; },
  type: async a => { await page.keyboard.type(a.text, { delay: 45 }); return {}; },
  key: async a => { await page.keyboard.press(a.key, { delay: 60 }); return {}; },
  dialogs: a => page.evaluate(async a => {
    const end = Date.now() + a.seconds * 1000;
    const dark = v => {
      if (!v.videoWidth) return null;
      const c = Object.assign(document.createElement('canvas'), { width: 100, height: 100 }).getContext('2d');
      c.drawImage(v, 0, 0, 100, 100);
      const d = c.getImageData(0, 0, 100, 100).data;
      let n = 0;
      for (let i = 0; i < d.length; i += 4) if (d[i] + d[i + 1] + d[i + 2] < 60) n++;
      return n / 10000;
    };
    const all = () => typeof dialogs === 'undefined' ? [] : [...dialogs.values()].map(d => {
      const r = d.video.getBoundingClientRect();
      return { win: d.win, offer: d.offer, seen: d.video.videoWidth > 0 && !d.video.className, vw: d.video.videoWidth, vh: d.video.videoHeight, x: r.x, y: r.y, w: r.width, h: r.height, focused: document.activeElement === d.video, dark: dark(d.video) };
    });
    const enough = () => a.count === 0 ? all().length === 0 : all().filter(d => d.seen).length >= a.count;
    const start = Date.now();
    while (Date.now() < end && !enough()) await new Promise(r => setTimeout(r, 50));
    const v = document.getElementById('video'), r = v.getBoundingClientRect(), k = Math.min(r.width / v.videoWidth, r.height / v.videoHeight);
    return { ok: enough(), ms: Date.now() - start, dialogs: all(), mainFocused: document.activeElement === v,
      main: { x: r.x + (r.width - v.videoWidth * k) / 2, y: r.y + (r.height - v.videoHeight * k) / 2, w: v.videoWidth * k, h: v.videoHeight * k } };
  }, a),
  mouse: async a => {
    const at = await page.evaluate(a => {
      const d = [...dialogs.values()].find(d => d.win === a.win); if (!d) return null;
      const r = d.video.getBoundingClientRect(); return { x: r.x + r.width * a.x, y: r.y + r.height * a.y };
    }, a);
    if (!at) return { error: 'no such dialog' };
    await page.mouse.move(at.x - 3, at.y); await page.mouse.move(at.x, at.y, { steps: 3 }); await page.waitForTimeout(120);
    if (a.click) await page.mouse.click(at.x, at.y, { delay: 60 });
    return at;
  },
  send: async a => { await page.evaluate(list => { for (const m of list) send(m); }, a.messages); return {}; },
  wheel: async a => { await page.mouse.wheel(0, a.dy); return {}; },
  paste: a => page.evaluate(text => {
    const d = new DataTransfer();
    d.setData('text/plain', text);
    window.dispatchEvent(new ClipboardEvent('paste', { clipboardData: d, bubbles: true, cancelable: true }));
    return {};
  }, a.text),
  copy: async a => {
    const done = await page.evaluate(text => {
      const t = document.createElement('textarea');
      t.value = text; document.body.appendChild(t); t.select();
      const ok = document.execCommand('copy');
      t.remove(); document.getElementById('video').focus();
      return ok;
    }, a.text);
    await page.keyboard.press('Meta+v', { delay: 60 });
    return { done };
  },
  fit: async () => { await page.evaluate(() => document.getElementById('fit').click()); return {}; },
  shot: async a => { await page.screenshot({ path: `${out}/${a.name}.png` }); return {}; },
  sound: a => page.evaluate(async a => {
    const end = Date.now() + a.seconds * 1000;
    const found = () => [...room.remoteParticipants.values()].flatMap(p => [...p.trackPublications.values()]).filter(p => p.kind === 'audio');
    while (Date.now() < end && !audioEls.size) await new Promise(r => setTimeout(r, 200));
    const offered = found().length, playing = audioEls.size;
    for (const p of found()) p.setSubscribed(true);
    await new Promise(r => setTimeout(r, 4000));
    return { playing, offered, forced: found().filter(p => p.track).length };
  }, a),
  list: async a => {
    const first = await context.newPage();
    first.on('console', m => notes.push(m.text().slice(0, 200)));
    const answer = await first.goto(a.url, { timeout: 20000 });
    const link = first.locator(`a[href*="win=${a.win}"]`).first();
    await link.waitFor({ timeout: 30000 });
    const href = await link.getAttribute('href');
    const [next] = await Promise.all([context.waitForEvent('page', { timeout: 8000 }).catch(() => first), link.click({ modifiers: a.tab ? ['Meta'] : [] })]);
    const end = Date.now() + 30000;
    let width = 0, asked = false;
    while (Date.now() < end && !width) {
      await next.waitForTimeout(300);
      width = await next.evaluate(() => document.getElementById('video').videoWidth).catch(() => 0);
    }
    const url = next.url();
    const same = next === first;
    await first.close(); if (!same) await next.close();
    return { href, url, width, same, policy: answer.headers()['content-security-policy'] || '' };
  },
  notes: async () => ({ notes }),
};

console.log(JSON.stringify({ ready: true }));
for await (const line of readline.createInterface({ input: process.stdin })) {
  const a = JSON.parse(line);
  try { console.log(JSON.stringify(await actions[a.do](a) ?? {})); }
  catch (e) { console.log(JSON.stringify({ error: String(e.message).slice(0, 400) })); }
}
await browser.close();
