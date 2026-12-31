const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const core = require('../porthole-core.js');

const html = fs.readFileSync(path.join(__dirname, '..', 'index.html'), 'utf8');

function pagePart(name, page) {
  const source = html.match(new RegExp(`^(async )?function ${name}\\([\\s\\S]*?^\\}`, 'm'))[0];
  return new Function('page', `with (page) { return (${source}); }`)(page);
}

test('a window page keeps asking for the list until it comes, because the host may not know the viewer yet', () => {
  for (const winId of [101, null]) {
    const asked = [];
    const page = { winId, hostWatch: core.createHostWatch(), hostP: null, listError: 'old', setLink() {}, closeDialogs: () => asked.push('no dialogs'), send: (m) => asked.push(m.t),
      openWindow: () => asked.push('open'), requestList: () => asked.push('list until answered') };
    assert.equal(pagePart('hostArrived', page)({ identity: 'host', sid: 'PA_1' }), true);
    assert.deepEqual(asked, ['no dialogs', ...(winId ? ['open'] : []), 'list until answered']);
  }
});

function refreshPage(state) {
  const page = { winId: null, listed: false, loaded: true, listError: null, hostP: null, windows: [], reloads: 0, asked: 0, shown: [], fetch: null,
    live: () => false, reachable: false, location: { reload() { page.reloads++; } }, render() { page.shown.push(page.listError); }, send() { page.asked++; }, ...state };
  page.PC = { RETRY: core.RETRY, hostReachable: async () => page.reachable, retry: (fn, done, every, times) => core.retry(fn, done, every, times, async () => {}) };
  page.requestList = pagePart('requestList', page);
  page.refresh = pagePart('refresh', page);
  return page;
}

test('Refresh without a connection connects again if the Mac answers, and otherwise still tells what is wrong', async () => {
  const page = refreshPage({ listError: 'This link has expired.', loaded: false });
  await page.refresh();
  assert.deepEqual([page.reloads, page.asked, page.listError], [0, 0, 'This link has expired.']);
  page.reachable = true;
  await page.refresh();
  assert.deepEqual([page.reloads, page.asked], [1, 0]);
});

test('Refresh pressed twice, or while the Mac is slow to answer, keeps the message', async () => {
  const page = refreshPage({ listError: 'This link has expired.', loaded: false });
  const first = page.refresh();
  assert.equal(page.listError, 'This link has expired.');
  await Promise.all([first, page.refresh()]);
  assert.equal(page.listError, 'This link has expired.');
});

test('Refresh while the host is not in the room keeps the message', async () => {
  const page = refreshPage({ live: () => true, listError: 'The host is not in the room.', loaded: false, reachable: true });
  await page.refresh();
  assert.deepEqual([page.reloads, page.asked, page.listError], [0, 0, 'The host is not in the room.']);
});

test('a host that never answers for its windows gets a message instead of an endless wait', async () => {
  const page = refreshPage({ live: () => true, hostP: {} });
  await page.refresh();
  assert.equal(page.asked, core.RETRY.list.times);
  assert.match(page.shown.at(-1), /did not answer/);
  const told = refreshPage({ live: () => true, hostP: {}, send() { told.listError = "Can't list windows."; } });
  await told.refresh();
  assert.equal(told.listError, "Can't list windows.");
  const open = refreshPage({ winId: 101, live: () => true, hostP: {}, loaded: false });
  await open.requestList();
  assert.equal(open.listError, null);
});

test('a duplicated tab of a guest gets its own client id, a reloaded one keeps it', () => {
  const tab = (stored) => {
    const store = new Map(stored);
    const leave = [];
    const cid = pagePart('guestCid', { window: { crypto: globalThis.crypto, addEventListener: (e, f) => { assert.equal(e, 'pagehide'); leave.push(f); } }, PC: core,
      sessionStorage: { getItem: (k) => store.get(k) ?? null, setItem: (k, v) => store.set(k, v), removeItem: (k) => store.delete(k) } })();
    return { cid, store, close: () => leave.forEach(f => f()) };
  };
  const first = tab([]);
  const copy = tab(first.store);
  assert.notEqual(copy.cid, first.cid);
  first.close();
  const reloaded = tab(first.store);
  assert.equal(reloaded.cid, first.cid);
});

test('a password link opened in a tab that already shows the page is used', () => {
  const listener = html.match(/^window\.addEventListener\('hashchange', (.*)\);$/m);
  assert.ok(listener, 'listens for a changed address');
  for (const [share, hash, reloads] of [[null, '#pw=a%2Bb', 1], [null, '#other', 0], ['tok', '#pw=a', 0]]) {
    let count = 0;
    new Function('share', 'location', 'PC', `return (${listener[1]});`)(share, { search: '', hash, reload: () => count++ }, core)();
    assert.equal(count, reloads, hash);
  }
});

const pasteSource = html.match(/^window\.addEventListener\('paste', (e => \{[\s\S]*?^\})\);$/m)[1];
const pasteInto = (page, text) => new Function('page', `with (page) { return (${pasteSource}); }`)(page)({ preventDefault() {}, clipboardData: { getData: () => text } });

test('holding Ctrl+V sends the text once and pastes every time', async () => {
  const sent = [], keys = [];
  const page = { showing: () => true, allowed: () => true, clip: core.createClipboard(), guest: null, PC: core, pictures: { focused: { win: 101 } }, keysTo: (p) => p.win, order: core.createSequence(), toast() {}, showClip() {},
    setTimeout: (f) => f(), send: (m) => keys.push(m), room: { localParticipant: { sendText: async (t) => { sent.push(t); } } } };
  for (let i = 0; i < 3; i++) pasteInto(page, 'hello');
  await new Promise(setImmediate);
  assert.deepEqual(sent, ['hello']);
  assert.equal(keys.length, 3 * core.pasteKeys(101).length);
});

test('a paste that is too big says so, others do not', async () => {
  for (const [text, guest, told] of [['é'.repeat(600000), null, true], ['é'.repeat(600000), {}, true], ['short', null, false], ['', null, false], ['', {}, false]]) {
    const toasts = [];
    const page = { showing: () => true, allowed: () => true, clip: core.createClipboard(), guest, PC: core, pictures: { focused: { win: 101 } }, keysTo: (p) => p.win, order: core.createSequence(), toast: (t) => toasts.push(t),
      showClip() {}, setTimeout: (f) => f(), send() {}, room: { localParticipant: { sendText: async () => {} } } };
    pasteInto(page, text);
    await new Promise(setImmediate);
    assert.equal(toasts.length, told ? 1 : 0);
    if (told) assert.match(toasts[0], /too long.*1 MB/);
  }
});

test('Back and Forward on the black bar beside the picture do not leave the page', () => {
  for (const kind of ['pointerdown', 'pointerup']) {
    const source = html.match(new RegExp(`^  video\\.addEventListener\\('${kind}', (e => \\{[\\s\\S]*?^  \\})\\);$`, 'm'))[1];
    for (const [button, mayInput, kept] of [[3, true, true], [4, true, true], [0, true, false], [3, false, false]]) {
      let prevented = false;
      const page = { unlockSound() {}, viewOnly() {}, showing: () => true, allowed: () => mayInput, video: null, geom() {}, sendMouse() {}, pointer: { down: () => [], up: () => [] }, performance };
      new Function('page', `with (page) { return (${source}); }`)(page)({ button, preventDefault: () => { prevented = true; } });
      assert.equal(prevented, kept, `${kind} of button ${button}`);
    }
  }
});
