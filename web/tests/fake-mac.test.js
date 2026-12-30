const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vm = require('node:vm');
const core = require('../porthole-core.js');
const { createFakeMac, PASSWORD } = require('../dev/server.js');

const dev = path.join(__dirname, '..', 'dev');
const html = fs.readFileSync(path.join(__dirname, '..', 'index.html'), 'utf8');

async function fakeMac(t, options = {}) {
  const lines = [];
  const mac = createFakeMac({ log: (line) => lines.push(line), answerAfter: 0, ...options });
  await new Promise(resolve => mac.listen(0, '127.0.0.1', resolve));
  t.after(() => { mac.close(); mac.closeAllConnections(); });
  return { mac, lines, base: `http://127.0.0.1:${mac.address().port}` };
}

async function until(done) {
  for (let i = 0; i < 200 && !done(); i++) await new Promise(r => setTimeout(r, 10));
  assert.ok(done(), String(done));
}

async function fakeLiveKit(base) {
  const page = vm.createContext({ fetch, TextDecoder, TextEncoder, console, setTimeout, setInterval, clearInterval, URL });
  page.window = page;
  vm.runInContext(await (await fetch(`${base}/livekit-client.umd.min.js`)).text(), page);
  return page.LivekitClient;
}

async function join(base, cred) {
  const LK = await fakeLiveKit(base);
  const reply = await (await fetch(base + core.tokenPath(cred))).json();
  const room = new LK.Room({});
  const got = [], tracks = [], ended = [];
  room.on(LK.RoomEvent.DataReceived, (payload, from, kind, topic) => got.push({ ...JSON.parse(new TextDecoder().decode(payload)), from: from.identity, topic }));
  room.on(LK.RoomEvent.TrackPublished, (pub) => tracks.push(pub.trackName));
  room.on(LK.RoomEvent.Disconnected, () => ended.push(room.state));
  await room.connect(reply.url, reply.token, {});
  const send = (msg) => room.localParticipant.publishData(new TextEncoder().encode(JSON.stringify(msg)), { topic: 'porthole' });
  return { room, reply, got, tracks, ended, send };
}

test('the fake Mac serves the page with its own LiveKit and nothing else from the folders', async (t) => {
  const { base } = await fakeMac(t);
  const page = await fetch(`${base}/`);
  assert.equal(page.headers.get('content-type'), 'text/html; charset=utf-8');
  assert.equal(await page.text(), html);
  for (const [, src] of html.matchAll(/<script src="([^"]+)"/g)) {
    const script = await fetch(`${base}/${src}`);
    assert.equal(script.status, 200, src);
    assert.equal(script.headers.get('content-type'), 'text/javascript');
  }
  assert.equal(await (await fetch(`${base}/livekit-client.umd.min.js`)).text(), fs.readFileSync(path.join(dev, 'fake-livekit.js'), 'utf8'));
  for (const name of ['package.json', 'dev/server.js', 'server.js', 'fake-livekit.js', 'tests/page.test.js', '%2e%2e/README.md', '..%2fREADME.md', '.js']) {
    assert.equal((await fetch(`${base}/${name}`)).status, 404, name);
  }
  assert.equal(await core.hostReachable((p, o) => fetch(base + p, o)), true);
});

test('the fake Mac sends the same headers as the real one', async (t) => {
  const { base } = await fakeMac(t);
  const swift = fs.readFileSync(path.join(__dirname, '../../Sources/PortholeCore/WebRoutes.swift'), 'utf8');
  const page = await fetch(`${base}/`);
  assert.equal(page.headers.get('content-security-policy'), swift.match(/contentPolicy = "([^"]+)"/)[1]);
  assert.equal(page.headers.get('referrer-policy'), swift.match(/"Referrer-Policy", "([^"]+)"/)[1]);
  const script = await fetch(`${base}/porthole-core.js`);
  assert.equal(script.headers.get('content-security-policy'), null);
  for (const answer of [page, script, await fetch(`${base}/hello`)]) assert.equal(answer.headers.get('x-content-type-options'), 'nosniff');
});

test('the fake Mac refuses a wrong password and an unknown link like the real one', async (t) => {
  const { base } = await fakeMac(t);
  const wrong = await fetch(base + core.tokenPath({ pw: 'nope' }));
  assert.equal(core.linkRefusal(wrong.status, await wrong.json()), null);
  assert.equal(wrong.status, 403);
  const gone = await fetch(base + core.tokenPath({ share: 'nope' }));
  assert.match(core.linkRefusal(gone.status, await gone.json()), /expired or was turned off/);
  assert.equal((await fetch(`${base}/fake/room?token=nope`)).status, 403);
});

test('the list and one window work, and every input message is printed', async (t) => {
  const { base, lines } = await fakeMac(t);
  const { room, got, tracks, send } = await join(base, { pw: PASSWORD });
  assert.equal(room.state, 'connected');
  assert.equal(room.remoteParticipants.get('host').identity, 'host');
  send({ t: 'list' });
  await until(() => got.length === 1);
  assert.deepEqual([got[0].t, got[0].from, got[0].topic], ['windows', 'host', 'porthole']);
  assert.ok(got[0].list.length >= 3);
  const { id, w, h } = got[0].list[0];
  send({ t: 'open', win: id });
  await until(() => got.length === 2);
  assert.deepEqual([got[1].t, got[1].win, got[1].track, got[1].w, got[1].h], ['opened', id, `win-${id}`, w, h]);
  assert.deepEqual(tracks, [`win-${id}`]);
  send({ t: 'mouse', win: id, kind: 'down', btn: 0, x: 0.25, y: 0.5 });
  send({ t: 'key', win: id, code: 0, down: true, mods: 0, s: 'a' });
  await until(() => lines.some(l => l.includes(' key ')));
  assert.ok(lines.some(l => l.includes(' mouse ') && l.includes('"x":0.25')));
  send({ t: 'open', win: 9 });
  await until(() => got.length === 3);
  assert.deepEqual([got[2].t, got[2].win], ['error', 9]);
});

test('a guest sees only the shared window and has to ask before it may type', async (t) => {
  const { base, lines } = await fakeMac(t);
  const { reply, got, send } = await join(base, { share: 'view-only', cid: 'a1b2c3d4' });
  assert.equal(reply.guest.control, false);
  const win = reply.guest.window;
  send({ t: 'list' });
  await until(() => got.length === 1);
  assert.deepEqual(got[0].list.map(w => w.id), [win]);
  send({ t: 'open', win: win + 1 });
  await until(() => got.length === 2);
  assert.deepEqual([got[1].t, got[1].msg], ['error', "This link doesn't share that window."]);
  send({ t: 'open', win });
  await until(() => got.some(m => m.t === 'opened'));
  send({ t: 'text', win, s: 'early' });
  await until(() => lines.some(l => l.includes('early')));
  assert.match(lines.find(l => l.includes('early')), /refused/);
  send({ t: 'ask', win });
  await until(() => got.some(m => m.t === 'control' && m.on));
  send({ t: 'text', win, s: 'later' });
  await until(() => lines.some(l => l.includes('later')));
  assert.doesNotMatch(lines.find(l => l.includes('later')), /refused/);
});

test('the other made-up links refuse control, give it at once or show the list', async (t) => {
  const { base } = await fakeMac(t);
  const refused = await join(base, { share: 'refused' });
  refused.send({ t: 'ask', win: refused.reply.guest.window });
  await until(() => refused.got.length === 1);
  assert.deepEqual([refused.got[0].t, refused.got[0].on], ['control', false]);
  assert.equal((await join(base, { share: 'control' })).reply.guest.control, true);
  const picker = await join(base, { share: 'picker' });
  assert.equal(picker.reply.guest.window, undefined);
  picker.send({ t: 'list' });
  await until(() => picker.got.length === 1);
  assert.ok(picker.got[0].list.length >= 3);
});

test('Fit to tab changes the size of the window', async (t) => {
  const { base } = await fakeMac(t);
  const { got, send } = await join(base, { pw: PASSWORD });
  send({ t: 'open', win: 101 });
  await until(() => got.length === 1);
  send({ t: 'resize', win: 101, w: 700, h: 500 });
  send({ t: 'list' });
  await until(() => got.length === 2);
  const { w, h } = got[1].list.find(x => x.id === 101);
  assert.deepEqual([w, h], [700, 500]);
});

test('a stopped fake Mac ends the connection, so the page reconnects', async (t) => {
  const { base, mac } = await fakeMac(t);
  const { ended } = await join(base, { pw: PASSWORD });
  mac.closeAllConnections();
  await until(() => ended.length === 1);
  assert.deepEqual(ended, ['disconnected']);
});

test('the fake LiveKit has everything the page uses, under names the real one has too', async (t) => {
  const { base } = await fakeMac(t);
  const LK = await fakeLiveKit(base);
  const real = fs.readFileSync(path.join(__dirname, '..', 'livekit-client.umd.min.js'), 'utf8');
  for (const [, name] of html.matchAll(/\bLK\.RoomEvent\.(\w+)/g)) {
    assert.ok(LK.RoomEvent[name], name);
    assert.ok(real.includes(`.${name}="${LK.RoomEvent[name]}"`), name);
  }
  const room = new LK.Room({});
  for (const [, name] of html.matchAll(/\broom\.(\w+)\(/g)) assert.equal(typeof room[name], 'function', name);
});

test('the command listens on 127.0.0.1 only and prints its addresses', async (t) => {
  const { spawn } = require('node:child_process');
  const child = spawn(process.execPath, [path.join(dev, 'server.js'), '0']);
  t.after(() => child.kill());
  let out = '';
  child.stdout.on('data', d => { out += d; });
  await until(() => out.includes('Ctrl+C'));
  const [, port] = out.match(/http:\/\/127\.0\.0\.1:(\d+)\//);
  assert.equal((await fetch(`http://127.0.0.1:${port}/`)).status, 200);
  const others = Object.values(os.networkInterfaces()).flat().filter(a => a.family === 'IPv4' && !a.internal).map(a => a.address);
  for (const address of ['[::1]', ...others]) await assert.rejects(fetch(`http://${address}:${port}/`), address);
  for (const link of ['view-only', 'refused', 'control', 'picker']) assert.ok(out.includes(`share=${link}`), link);
});

test('nothing from the dev folder goes into the app, and it needs no packages', () => {
  const bundle = fs.readFileSync(path.join(__dirname, '../../scripts/bundle.sh'), 'utf8');
  assert.match(bundle, /find web -maxdepth 1 -type f/);
  assert.equal(bundle.match(/\bweb\b.*-exec|find web|cp .*\bweb\//g).length, 1);
  for (const file of fs.readdirSync(dev)) {
    for (const [, name] of fs.readFileSync(path.join(dev, file), 'utf8').matchAll(/require\('([^']+)'\)/g)) {
      assert.ok(name.startsWith('node:') || name.startsWith('.'), `${file} needs ${name}`);
    }
  }
});

test('a dialog that is not attached to the window is offered to everyone who has the window open', async (t) => {
  const { base } = await fakeMac(t);
  const owner = await join(base, { pw: PASSWORD });
  const guest = await join(base, { share: 'view-only' });
  owner.send({ t: 'open', win: 101 });
  await until(() => owner.got.length === 1);
  const { w, h } = owner.got[0];
  const press = (win, x, y, btn = 0) => owner.send({ t: 'mouse', win, kind: 'down', btn, x, y });
  press(101, 60 / w, 140 / h);
  await until(() => owner.got.length === 2);
  const dialog = owner.got[1];
  assert.deepEqual([dialog.t, dialog.of, dialog.pw, dialog.ph], ['companion', 101, w, h]);
  guest.send({ t: 'open', win: dialog.win });
  await until(() => guest.got.length === 1);
  assert.equal(guest.got[0].t, 'error');
  guest.send({ t: 'open', win: 101 });
  await until(() => guest.got.some(m => m.t === 'companion'));
  for (const viewer of [owner, guest]) {
    viewer.send({ t: 'open', win: dialog.win });
    await until(() => viewer.tracks.includes(`win-${dialog.win}`));
  }
  guest.send({ t: 'key', win: dialog.win, code: 53, down: true });
  owner.send({ t: 'resize', win: 101, w: 1000, h: 700 });
  await until(() => owner.got.filter(m => m.t === 'companion').length === 2);
  assert.equal(owner.got.at(-1).pw, 1000);
  owner.send({ t: 'key', win: dialog.win, code: 53, down: true });
  await until(() => guest.got.some(m => m.t === 'closed' && m.win === dialog.win));
});

test('a right click opens a small menu at the mouse, and a click elsewhere closes it', async (t) => {
  const { base } = await fakeMac(t);
  const { got, send } = await join(base, { pw: PASSWORD });
  send({ t: 'open', win: 101 });
  await until(() => got.length === 1);
  const { w, h } = got[0];
  send({ t: 'mouse', win: 101, kind: 'down', btn: core.btnOf({ button: 2 }), x: 0.5, y: 0.5 });
  await until(() => got.length === 2);
  const menu = got[1];
  assert.deepEqual([menu.t, menu.x, menu.y], ['companion', w / 2, h / 2]);
  assert.ok(menu.w < 250);
  send({ t: 'mouse', win: 101, kind: 'down', btn: 0, x: 0.9, y: 0.9 });
  await until(() => got.length === 3);
  assert.deepEqual([got[2].t, got[2].win], ['closed', menu.win]);
});
