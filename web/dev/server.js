const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');

const WEB = path.join(__dirname, '..');
const HOST_NAME = 'Fake Mac';
const PASSWORD = 'fake-password';
const TYPES = { '.js': 'text/javascript', '.css': 'text/css', '.png': 'image/png', '.webmanifest': 'application/manifest+json' };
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
];

function createFakeMac({ log = console.log, answerAfter = 1500 } = {}) {
  const windows = new Map(madeUpWindows().map(w => [w.id, w]));
  const viewers = new Map();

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

  function open(viewer, id) {
    if (!covers(viewer, id)) return refuse(viewer, id, "This link doesn't share that window.");
    const w = windows.get(id);
    if (!w) return refuse(viewer, id, "That window can't be shared.");
    if (!viewer.open.has(id)) tell(viewer, { kind: 'track', window: w });
    viewer.open.add(id);
    say(viewer, { t: 'opened', win: id, track: `win-${id}`, w: w.w, h: w.h });
  }

  function resize(id, w, h) {
    Object.assign(windows.get(id), { w: Math.max(200, Math.round(w)), h: Math.max(150, Math.round(h)) });
    for (const v of viewers.values()) if (v.open.has(id)) tell(v, { kind: 'size', window: windows.get(id) });
  }

  function answerAsk(viewer) {
    viewer.controlling = viewer.controlling || viewer.link.allows;
    say(viewer, viewer.controlling ? { t: 'control', on: true } : { t: 'control', on: false, msg: "The host didn't allow control. You can keep watching." });
  }

  function input(viewer, m) {
    const accepted = viewer.controlling && viewer.open.has(m.win);
    log(`${viewer.name} ${accepted ? '' : 'refused '}${m.t} ${JSON.stringify({ ...m, t: undefined })}`);
    if (accepted && m.t === 'resize') resize(m.win, m.w, m.h);
  }

  function receive(viewer, m) {
    if (INPUT.has(m.t)) return input(viewer, m);
    const visible = [...windows.values()].filter(w => covers(viewer, w.id));
    if (m.t === 'list') say(viewer, { t: 'windows', list: visible });
    else if (m.t === 'open') open(viewer, m.win);
    else if (m.t === 'close') viewer.open.delete(m.win);
    else if (m.t === 'thumb') for (const window of visible) tell(viewer, { kind: 'image', topic: 'porthole-thumb', window });
    else if (m.t === 'icon' && windows.has(m.win)) tell(viewer, { kind: 'image', topic: 'porthole-icon', window: windows.get(m.win) });
    else if (m.t === 'ask' && viewer.link) setTimeout(() => answerAsk(viewer), answerAfter);
  }

  function answer(res, status, type, body) {
    res.writeHead(status, { 'Content-Type': type, 'Content-Length': Buffer.byteLength(body), 'Cache-Control': 'no-store' });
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
    if (pathname === '/' || pathname === '/index.html') answer(res, 200, 'text/html; charset=utf-8', fs.readFileSync(path.join(WEB, 'index.html')));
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
