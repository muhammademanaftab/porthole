const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const core = require('../porthole-core.js');

const html = fs.readFileSync(path.join(__dirname, '..', 'index.html'), 'utf8');

const source = (name) => html.match(new RegExp(`^function ${name}\\((.*\\}$|[\\s\\S]*?^\\})`, 'm'))[0];
const box = (left, top, width, height) => ({ left, top, width, height });
const offer = (x, y, w, h, pw = 800, ph = 600) => ({ t: 'companion', win: 11, of: 10, x, y, w, h, pw, ph });

const tab = box(0, 0, 1512, 945);
const picture = box(100, 245, 800, 600);

test('a dialog goes where CompanionRules.placement puts it on a Mac', () => {
  assert.deepEqual(core.placeDialog(offer(150, 28, 500, 300), picture, tab), box(250, 273, 500, 300));
  assert.deepEqual(core.placeDialog(offer(150, 28, 500, 300, 1600, 1200), picture, tab), box(175, 259, 250, 150));
  assert.deepEqual(core.placeDialog(offer(2800, 200, 260, 160), picture, tab), box(370, 392, 260, 160));
  assert.deepEqual(core.placeDialog(offer(700, -40, 400, 300), box(1000, -255, 800, 600), tab), box(1112, 0, 400, 300));
});

test('the margin for a dialog beside its window matches the Swift side', () => {
  const swift = fs.readFileSync(path.join(__dirname, '../../Sources/PortholeCore/Companions.swift'), 'utf8');
  const margin = Number(swift.match(/nearMargin: CGFloat = (\d+)/)[1]);
  assert.equal(core.placeDialog(offer(800 + margin - 1, 0, 100, 100), picture, tab).left, 100 + 800 + margin - 1);
  assert.equal(core.placeDialog(offer(800 + margin, 0, 100, 100), picture, tab).left, 450);
});

test('a dialog that is bigger than the tab is made smaller, because nobody could move it', () => {
  const small = box(0, 0, 400, 300);
  assert.deepEqual(core.placeDialog(offer(-50, -50, 1000, 600), small, small), box(0, 0, 400, 240));
  assert.deepEqual(core.placeDialog(offer(100, 100, 100, 1200), small, small), box(50, 0, 25, 300));
});

test('a dialog follows the picture when the tab gets another size', () => {
  const at = (width, height) => {
    const stage = box(0, 0, width, height);
    return core.placeDialog(offer(200, 150, 400, 300), core.pictureIn(stage, 1600, 1200), stage);
  };
  assert.deepEqual(at(800, 600), box(200, 150, 400, 300));
  assert.deepEqual(at(400, 300), box(100, 75, 200, 150));
  assert.deepEqual(at(1000, 600), box(300, 150, 400, 300));
});

test('pictureIn finds the picture between its black bars, also before its size is known', () => {
  assert.deepEqual(core.pictureIn(box(10, 0, 1000, 600), 800, 600), box(110, 0, 800, 600));
  assert.deepEqual(core.pictureIn(box(0, 0, 1000, 600), 0, 0), box(0, 0, 1000, 600));
});

const surface = (win) => ({ win, keys: new Set() });

test('the newest dialog gets the keys, and they go back when it closes', () => {
  const main = surface(10), panel = surface(11), menu = surface(12);
  const pictures = core.createPictures(main);
  assert.equal(pictures.focused, main);
  pictures.focus(panel);
  pictures.focus(menu);
  assert.equal(pictures.focused, menu);
  assert.deepEqual(pictures.order, [main, panel, menu]);
  pictures.remove(menu);
  assert.equal(pictures.focused, panel);
  pictures.focus(main);
  assert.equal(pictures.focused, main);
  pictures.remove(panel);
  assert.deepEqual(pictures.order, [main]);
});

test('closing a dialog that never had the keys changes nothing', () => {
  const main = surface(10);
  const pictures = core.createPictures(main);
  pictures.remove(surface(11));
  assert.equal(pictures.focused, main);
});

test('a key is let go in the window where it was pressed last', () => {
  const main = surface(10), menu = surface(11);
  const pictures = core.createPictures(main);
  pictures.forKey('MetaLeft', true).keys.add('MetaLeft');
  pictures.focus(menu);
  assert.equal(pictures.forKey('MetaLeft', false), main);
  assert.equal(pictures.forKey('KeyA', false), menu);
  assert.equal(pictures.forKey('MetaLeft', true), menu);
  assert.equal(main.keys.has('MetaLeft'), false);
});

function dialogPage(state = {}) {
  const sent = [], focused = [];
  const element = () => ({ style: {}, handlers: {}, addEventListener(e, f) { this.handlers[e] = f; }, focus() { focused.push(this); }, remove() { this.removed = true; } });
  const page = { winId: 10, guest: null, sent, focused, PC: { ...core, retry: async (fn, done) => { fn(); page.done = done; await page.waited; } }, isMac: true, opened: true, hostP: { trackPublications: new Map() },
    dialogs: new Map(), video: element(), document: { createElement: element }, $: () => ({ append(v) { page.shown = v; } }), screen: { width: 1, height: 1 }, devicePixelRatio: 2,
    send: (m) => sent.push(m), takeInput() {}, takeTrack: (pub) => sent.push(pub), waited: new Promise(() => {}), geom: () => ({ rect: box(0, 0, 800, 600), vw: 800, vh: 600 }), ...state };
  const names = ['openMessage', 'newPicture', 'focusPicture', 'focusOn', 'placeDialogs', 'dialogOffered', 'addDialog', 'dialogOpened', 'dialogClosed', 'closeDialogs'];
  const sources = names.map(source).join('\n');
  Object.assign(page, new Function('page', `with (page) { ${sources}\n return { ${names.join(', ')} }; }`)(page));
  page.main = page.newPicture(10, page.video);
  page.pictures = core.createPictures(page.main);
  return page;
}

test('an offered dialog is opened, shown with its first picture and gets the keys', () => {
  const page = dialogPage();
  page.dialogOffered(offer(100, 50, 200, 100));
  assert.deepEqual(page.sent.map(m => [m.t, m.win]), [['open', 11]]);
  const d = page.dialogs.get(11);
  assert.equal(d.video.className, 'waiting');
  assert.equal(page.pictures.focused, page.main);
  assert.equal(page.done(), false);
  page.hostP.trackPublications.set('a', { trackName: 'win-11' });
  page.dialogOpened(d, 'win-11');
  assert.ok(page.done());
  assert.deepEqual(page.sent[1], { trackName: 'win-11' });
  d.video.handlers.loadeddata();
  assert.equal(d.video.className, '');
  assert.deepEqual([d.video.style.left, d.video.style.top, d.video.style.width, d.video.style.height], ['100px', '50px', '200px', '100px']);
  assert.equal(page.pictures.focused, d);
  assert.equal(page.focused.at(-1), d.video);
  page.dialogOffered(offer(120, 60, 200, 100));
  assert.equal(page.dialogs.get(11), d);
  assert.equal(d.video.style.left, '120px');
  assert.equal(page.sent.length, 2);
  page.dialogClosed(d);
  assert.equal(d.video.removed, true);
  assert.equal(page.pictures.focused, page.main);
  assert.equal(page.focused.at(-1), page.video);
});

test('a menu that closes before its picture comes never shows and takes no keys', () => {
  const page = dialogPage();
  page.dialogOffered(offer(0, 0, 50, 50));
  const d = page.dialogs.get(11);
  page.closeDialogs();
  assert.equal(page.done(), true);
  d.video.handlers.loadeddata();
  assert.equal(page.pictures.focused, page.main);
  page.dialogOffered(offer(0, 0, 50, 50));
  const again = page.dialogs.get(11);
  page.dialogClosed(d);
  assert.equal(page.dialogs.get(11), again);
});

test('dialogs stay above their window after a click on it, and the window stays below the notices', () => {
  const page = dialogPage();
  const shown = [11, 12].map(win => {
    page.dialogOffered({ ...offer(0, 0, 50, 50), win });
    const d = page.dialogs.get(win);
    d.video.handlers.loadeddata();
    return d;
  });
  page.focusOn(page.main);
  assert.equal(page.pictures.focused, page.main);
  assert.equal(page.video.style.zIndex, undefined);
  assert.ok(shown[1].video.style.zIndex > shown[0].video.style.zIndex);
  page.focusOn(shown[0]);
  assert.ok(shown[0].video.style.zIndex > shown[1].video.style.zIndex);
});

test('a key that a guest holds while a dialog closes is still let go afterwards', () => {
  const release = (guest) => {
    const page = dialogPage({ guest });
    page.dialogOffered(offer(0, 0, 50, 50));
    const d = page.dialogs.get(11);
    d.video.handlers.loadeddata();
    page.pictures.forKey('ShiftLeft', true).keys.add('ShiftLeft');
    page.dialogClosed(d);
    const holder = page.pictures.forKey('ShiftLeft', false);
    return core.keyMessages({ code: 'ShiftLeft', key: 'Shift' }, false, true, 10, holder.keys).send;
  };
  assert.deepEqual(release({ link: 'x' }).map(m => [m.win, m.down]), [[10, false]]);
  assert.deepEqual(release(null), []);
});

test('a dialog that never opens is forgotten, so a new offer can try again', async () => {
  const page = dialogPage({ waited: Promise.resolve() });
  page.dialogOffered(offer(0, 0, 50, 50));
  await new Promise(setImmediate);
  assert.equal(page.dialogs.size, 0);
});

test('a dialog of another window is not shown', () => {
  const page = dialogPage();
  page.dialogOffered({ ...offer(0, 0, 50, 50), of: 9 });
  assert.equal(page.dialogs.size, 0);
  assert.deepEqual(page.sent, []);
});

test('dialogs end with their window and with the host, and a new host offers them again', () => {
  assert.ok(source('hostLeft').includes('closeDialogs();'));
  assert.ok(source('hostArrived').includes('closeDialogs();'));
  assert.match(html, /m\.t === 'closed' && m\.win === winId\) \{ closeDialogs\(\); overlay\('closed'\); \}/);
});

test('keys go to the dialog for a password viewer, and to the shared window for a guest, whose keys the host checks for the whole family', () => {
  const [, body] = html.match(/^const keysTo = (.*);$/m);
  const keysTo = (guest) => new Function('guest', 'winId', `return ${body};`)(guest, 10);
  assert.equal(keysTo(null)({ win: 11 }), 11);
  assert.equal(keysTo({ link: 'x' })({ win: 11 }), 10);
  assert.ok(html.includes('PC.keyMessages(e, down, isMac, keysTo(p), p.keys)'));
  assert.ok(html.includes('PC.releaseKeys(keysTo(p), p.keys)'));
  assert.ok(html.includes('const win = keysTo(pictures.focused);'));
});
