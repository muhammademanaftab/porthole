const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');

const WEB = path.join(__dirname, '..');
const HOST_NAME = 'Fake Mac';
const PASSWORD = 'fake-password';
const TYPES = { '.js': 'text/javascript', '.css': 'text/css', '.png': 'image/png', '.webmanifest': 'application/manifest+json' };
const PAGE_HEADERS = {
  'Content-Security-Policy': "default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; connect-src 'self' ws: http:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
  'Referrer-Policy': 'same-origin',
};
const LINKS = {
  'view-only': { window: 101, control: false, allows: true, about: 'watches one window, and Ask to Control is allowed' },
  refused: { window: 101, control: false, allows: false, about: 'the same, but Ask to Control is refused' },
  control: { window: 101, control: true, allows: true, about: 'may type and click at once' },
  picker: { control: true, allows: true, about: 'sees the window list' },
};
const INPUT = new Set(['key', 'text', 'mouse', 'scroll', 'resize']);

const madeUpWindows = () => [
  { id: 101, app: 'TextEdit', title: 'Shopping List', w: 900, h: 620 },
  { id: 102, app: 'Safari', title: 'Train times', w: 1280, h: 800 },
  { id: 103, app: 'Terminal', title: '', w: 720, h: 460 },
].map(w => ({ ...w, buttons: [{ label: 'Open a dialog', does: 'dialog', x: 24, y: 124, w: 150, h: 32 }] }));

const DIALOG = { app: 'Dialog', title: '', text: 'This dialog is not attached to the window.', w: 420, h: 220,
  buttons: [{ label: 'Cancel', does: 'close', x: 200, y: 170, w: 90, h: 30 }, { label: 'Open', does: 'close', x: 306, y: 170, w: 90, h: 30 }] };
const MENU = { app: 'Menu', title: '', menu: true, w: 180, h: 68,
  buttons: [{ label: 'Open a dialog', does: 'dialog', x: 4, y: 6, w: 172, h: 28 }, { label: 'Do nothing', does: 'close', x: 4, y: 34, w: 172, h: 28 }] };
const ESCAPE = 53, RETURN = 36, RIGHT_BUTTON = 1;

function createFakeMac({ log = console.log, answerAfter = 1500 } = {}) {
  const windows = new Map(madeUpWindows().map(w => [w.id, w]));
  const companions = new Map();
  const viewers = new Map();
  let nextCompanion = 201;

  const covers = (viewer, id) => !viewer.link || !viewer.link.window || viewer.link.window === id;
  const tell = (viewer, line) => { if (viewer.stream) viewer.stream.write(JSON.stringify(line) + '\n'); };
  const say = (viewer, message) => tell(viewer, { kind: 'message', message });
  const refuse = (viewer, win, msg) => say(viewer, { t: 'error', win, msg });

  function newViewer(link) {
    const token = crypto.randomUUID();
    const name = `${link ? 'guest' : 'view'}-${token.slice(0, 4)}`;
    viewers.set(token, { name, link, controlling: !link || link.control, open: new Set(), stream: null });
    return token;
  }

  function offer(viewer, { window, of, x, y }) {
    const { w: pw, h: ph } = windows.get(of);
    if (viewer.open.has(of)) say(viewer, { t: 'companion', win: window.id, of, x, y, w: window.w, h: window.h, pw, ph });
  }

  function openCompanion(kind, of, at) {
    const window = { ...kind, id: nextCompanion++ };
    const { w, h } = windows.get(of);
    const c = { window, of, x: at ? at.x : (w - window.w) / 2, y: at ? at.y : (h - window.h) / 3 };
    companions.set(window.id, c);
    for (const v of viewers.values()) offer(v, c);
  }

  function closeCompanion({ window }) {
    companions.delete(window.id);
    for (const v of viewers.values()) {
      if (v.open.delete(window.id)) tell(v, { kind: 'untrack', window });
      say(v, { t: 'closed', win: window.id });
    }
  }

  function press(m) {
    const c = companions.get(m.win);
    const { id, w, h, buttons } = c ? c.window : windows.get(m.win);
    const x = m.x * w, y = m.y * h;
    for (const other of [...companions.values()]) if (other.window.menu && other !== c) closeCompanion(other);
    if (m.btn === RIGHT_BUTTON && !c) return openCompanion(MENU, id, { x, y });
    const button = buttons.find(b => x >= b.x && x <= b.x + b.w && y >= b.y && y <= b.y + b.h);
    if (!button) return;
    if (c) closeCompanion(c);
    if (button.does === 'dialog') openCompanion(DIALOG, c ? c.of : id);
  }

  function pressKey(m) {
    const c = companions.get(m.win) || [...companions.values()].filter(x => x.of === m.win).pop();
    if (c && (m.code === ESCAPE || m.code === RETURN)) closeCompanion(c);
  }

  function open(viewer, id) {
    const c = companions.get(id);
    if (c ? !viewer.open.has(c.of) : !covers(viewer, id)) return refuse(viewer, id, "This link doesn't share that window.");
    const w = c ? c.window : windows.get(id);
    if (!w) return refuse(viewer, id, "That window can't be shared.");
    if (!viewer.open.has(id)) tell(viewer, { kind: 'track', window: w });
    viewer.open.add(id);
    say(viewer, { t: 'opened', win: id, track: `win-${id}`, w: w.w, h: w.h });
    for (const mine of companions.values()) if (mine.of === id) offer(viewer, mine);
  }

  function resize(id, w, h) {
    Object.assign(windows.get(id), { w: Math.max(200, Math.round(w)), h: Math.max(150, Math.round(h)) });
    for (const v of viewers.values()) if (v.open.has(id)) tell(v, { kind: 'size', window: windows.get(id) });
    for (const c of companions.values()) if (c.of === id) for (const v of viewers.values()) offer(v, c);
  }

  function answerAsk(viewer) {
    viewer.controlling = viewer.controlling || viewer.link.allows;
    say(viewer, viewer.controlling ? { t: 'control', on: true } : { t: 'control', on: false, msg: "The host didn't allow control. You can keep watching." });
  }

  function input(viewer, m) {
    const accepted = viewer.controlling && viewer.open.has(m.win);
    log(`${viewer.name} ${accepted ? '' : 'refused '}${m.t} ${JSON.stringify({ ...m, t: undefined })}`);
    if (!accepted) return;
    if (m.t === 'resize' && windows.has(m.win)) resize(m.win, m.w, m.h);
    if (m.t === 'mouse' && m.kind === 'down') press(m);
    if (m.t === 'key' && m.down) pressKey(m);
  }

  function receive(viewer, m) {
    if (INPUT.has(m.t)) return input(viewer, m);
    const visible = [...windows.values()].filter(w => covers(viewer, w.id));
    if (m.t === 'list') say(viewer, { t: 'windows', list: visible.map(({ id, app, title, w, h }) => ({ id, app, title, w, h })) });
    else if (m.t === 'open') open(viewer, m.win);
    else if (m.t === 'close') viewer.open.delete(m.win);
    else if (m.t === 'thumb') for (const window of visible) tell(viewer, { kind: 'image', topic: 'porthole-thumb', window });
    else if (m.t === 'icon' && windows.has(m.win)) tell(viewer, { kind: 'image', topic: 'porthole-icon', window: windows.get(m.win) });
    else if (m.t === 'ask' && viewer.link) setTimeout(() => answerAsk(viewer), answerAfter);
  }

  function answer(res, status, type, body, headers = {}) {
    res.writeHead(status, { 'Content-Type': type, 'Content-Length': Buffer.byteLength(body), ...headers, 'X-Content-Type-Options': 'nosniff', 'Cache-Control': 'no-store' });
    res.end(body);
  }
  const json = (res, status, body) => answer(res, status, 'application/json', JSON.stringify(body));

  function token(req, res, query) {
    const url = `ws://${req.headers.host}`;
    if (query.has('share')) {
      const id = query.get('share');
      const link = Object.hasOwn(LINKS, id) ? LINKS[id] : null;
      if (!link) return json(res, 403, { error: 'This link has expired or was turned off. Ask for a new one.', expired: true });
      const expires = new Date(Date.now() + 86400000).toISOString();
      return json(res, 200, { url, token: newViewer(link), guest: { link: id, label: id, control: link.control, expires, host: HOST_NAME, window: link.window } });
    }
    if (query.get('pw') !== PASSWORD) return json(res, 403, { error: 'wrong password' });
    json(res, 200, { url, token: newViewer(null) });
  }

  function room(req, res, query) {
    const viewer = viewers.get(query.get('token'));
    if (!viewer) return json(res, 403, { error: 'unknown token' });
    if (req.method === 'POST') {
      let body = '';
      req.setEncoding('utf8').on('data', part => { body += part; }).on('end', () => {
        const { message, clipboard } = JSON.parse(body);
        if (message) receive(viewer, message);
        else log(`${viewer.name} ${viewer.controlling ? '' : 'refused '}clipboard ${JSON.stringify(clipboard)}`);
        json(res, 200, {});
      });
      return;
    }
    res.writeHead(200, { 'Content-Type': 'application/x-ndjson', 'Cache-Control': 'no-store' });
    res.flushHeaders();
    viewer.stream = res;
    log(`${viewer.name} joined`);
    res.on('close', () => { viewers.delete(query.get('token')); log(`${viewer.name} left`); });
  }

  function file(res, name) {
    const type = TYPES[path.extname(name)];
    if (!type || name.includes('/') || name.includes('\\')) return answer(res, 404, 'text/plain', 'not found');
    const source = name === 'livekit-client.umd.min.js' ? path.join(__dirname, 'fake-livekit.js') : path.join(WEB, name);
    if (!fs.existsSync(source)) return answer(res, 404, 'text/plain', 'not found');
    answer(res, 200, type, fs.readFileSync(source));
  }

  return http.createServer((req, res) => {
    const { pathname, searchParams } = new URL(req.url, 'http://fake-mac');
    if (pathname === '/' || pathname === '/index.html') answer(res, 200, 'text/html; charset=utf-8', fs.readFileSync(path.join(WEB, 'index.html')), PAGE_HEADERS);
    else if (pathname === '/hello') json(res, 200, { app: 'porthole', name: HOST_NAME, version: 1 });
    else if (pathname === '/token') token(req, res, searchParams);
    else if (pathname === '/fake/room') room(req, res, searchParams);
    else file(res, pathname.slice(1));
  });
}

if (require.main === module) {
  const mac = createFakeMac();
  mac.on('error', (err) => {
    console.error(err.code === 'EADDRINUSE' ? `Port ${err.port} is in use. Choose another one: node web/dev/server.js ${err.port + 1}` : err.message);
    process.exit(1);
  });
  mac.listen(Number(process.argv[2] || 8787), '127.0.0.1', () => {
    const base = `http://127.0.0.1:${mac.address().port}/`;
    console.log(`Fake Mac: ${base}\nPassword: ${PASSWORD}\n\nShare links:`);
    for (const [id, link] of Object.entries(LINKS)) console.log(`  ${base}?share=${id}  (${link.about})`);
    console.log('\nInput messages are printed here. Stop it with Ctrl+C.\n');
  });
}

module.exports = { createFakeMac, PASSWORD };
