const test = require('node:test');
const assert = require('node:assert/strict');
const core = require('../porthole-core.js');
const { createClipboard, isCopyShortcut } = core;

test('paste sends this computer\'s text once, then only the keys while both sides hold it', () => {
  const c = createClipboard();
  assert.deepEqual(c.paste('one', false), { text: true, keys: true, unsure: false });
  c.sent('one');
  assert.deepEqual(c.paste('one', false), { text: false, keys: true, unsure: false });
  assert.deepEqual(c.paste('two', false), { text: true, keys: true, unsure: false });
});

test('paste without local text sends only the keys', () => {
  assert.deepEqual(createClipboard().paste('', false), { text: false, keys: true, unsure: false });
});

test('paste of text over the size limit sends nothing', () => {
  assert.deepEqual(createClipboard().paste('a'.repeat(core.CLIP_MAX_BYTES + 1), false), { text: false, keys: false, unsure: false });
});

test('text waiting to be copied here is not overwritten by older local text', () => {
  const c = createClipboard();
  c.macCopied('from the Mac', true);
  assert.equal(c.waiting(), 'from the Mac');
  assert.deepEqual(c.paste('old', false), { text: false, keys: true, unsure: false });
  assert.deepEqual(c.paste('old', false), { text: false, keys: true, unsure: false });
  assert.deepEqual(c.paste('a'.repeat(core.CLIP_MAX_BYTES + 1), false).text, false);
  assert.equal(c.waiting(), 'from the Mac');
});

test('oversized old local text does not stop a paste of what the Mac copied', () => {
  const c = createClipboard();
  c.macCopied('from the Mac', true);
  assert.deepEqual(c.paste('a'.repeat(core.CLIP_MAX_BYTES + 1), false), { text: false, keys: true, unsure: false });
});

test('text that differs from what was here when the Mac copied is a new copy and is sent', () => {
  const c = createClipboard();
  c.paste('old', false); c.sent('old');
  c.macCopied('from the Mac', true);
  c.left();
  assert.deepEqual(c.paste('new', false), { text: true, keys: true, unsure: false });
  assert.deepEqual(c.paste('new', false), { text: true, keys: true, unsure: false }, 'a repeat before the text has gone');
  c.sent('new');
  assert.equal(c.waiting(), null);
  assert.deepEqual(c.paste('new', false), { text: false, keys: true, unsure: false });
});

test('a new copy is also seen after a first paste showed the old local text', () => {
  const c = createClipboard();
  c.macCopied('from the Mac', true);
  c.paste('old', false);
  c.left();
  assert.equal(c.paste('old', false).text, false);
  assert.equal(c.paste('new', false).text, true);
});

test('a new copy is seen after pasting while this computer held no text', () => {
  const c = createClipboard();
  c.macCopied('from the Mac', true);
  c.paste('', false);
  assert.equal(c.paste('new', false).text, true);
});

test('when the page was left and the local text was never seen, the Mac keeps its clipboard and the page says so', () => {
  const left = createClipboard();
  left.macCopied('from the Mac', true);
  left.left();
  assert.deepEqual(left.paste('either', false), { text: false, keys: true, unsure: true });
  assert.deepEqual(left.paste('either', false), { text: false, keys: true, unsure: false });

  const background = createClipboard();
  background.macCopied('from the Mac', false);
  assert.deepEqual(background.paste('either', false), { text: false, keys: true, unsure: true });

  const stale = createClipboard();
  stale.paste('old', false); stale.sent('old');
  stale.left();
  stale.macCopied('from the Mac', true);
  assert.equal(stale.paste('copied before the Mac copied', false).text, false);
});

test('after Copy here, paste sends local text again', () => {
  const c = createClipboard();
  c.macCopied('from the Mac', true);
  c.taken('from the Mac');
  assert.equal(c.waiting(), null);
  assert.deepEqual(c.paste('from the Mac', false), { text: false, keys: true, unsure: false });
  assert.deepEqual(c.paste('new', false), { text: true, keys: true, unsure: false });
  c.sent('new');
  c.macCopied('second', true);
  assert.equal(c.paste('new', false).text, false);
});

test('local text equal to the waiting text means it was already taken here', () => {
  const c = createClipboard();
  c.macCopied('from the Mac', true);
  c.left();
  assert.deepEqual(c.paste('from the Mac', false), { text: false, keys: true, unsure: false });
  assert.equal(c.waiting(), null);
  assert.equal(c.paste('new', false).text, true);
});

test('text that differs only in its line endings is the same text', () => {
  for (const [mac, here] of [['l1\nl2', 'l1\r\nl2'], ['l1\r\nl2', 'l1\nl2'], ['l1\rl2', 'l1\nl2']]) {
    const waiting = createClipboard();
    waiting.paste('old', false); waiting.sent('old');
    waiting.macCopied(mac, true);
    waiting.left();
    assert.deepEqual(waiting.paste(here, false), { text: false, keys: true, unsure: false });
    assert.equal(waiting.waiting(), null);

    const taken = createClipboard();
    taken.macCopied(mac, true);
    taken.taken(mac);
    assert.deepEqual(taken.paste(here, false), { text: false, keys: true, unsure: false });

    const stale = createClipboard();
    stale.taken(mac);
    stale.macCopied('from the Mac', true);
    assert.deepEqual(stale.paste(here, false), { text: false, keys: true, unsure: false });

    const sent = createClipboard();
    sent.sent(mac);
    assert.deepEqual(sent.paste(here, false), { text: false, keys: true, unsure: false });
  }
});

test('a copy shortcut sent to the Mac protects the copy before its text arrives, until the page is left', () => {
  const c = createClipboard();
  c.copying();
  assert.equal(c.waiting(), null);
  assert.deepEqual(c.paste('old', false), { text: false, keys: true, unsure: false });
  c.left();
  assert.deepEqual(c.paste('old', false), { text: true, keys: true, unsure: false });

  const again = createClipboard();
  again.macCopied('first', true);
  again.copying();
  assert.equal(again.waiting(), 'first');
  again.paste('old', false);
  again.left();
  again.copying();
  assert.equal(again.paste('copied before the second copy', false).text, false);
});

test('a guest always sends the text and then the keys, and nothing without text', () => {
  const c = createClipboard();
  for (let i = 0; i < 2; i++) {
    assert.deepEqual(c.paste('same', true), { text: true, keys: true, unsure: false });
    c.sent('same');
  }
  assert.deepEqual(c.paste('', true), { text: false, keys: false, unsure: false });
  assert.deepEqual(c.paste('a'.repeat(core.CLIP_MAX_BYTES + 1), true), { text: false, keys: false, unsure: false });
});

test('isCopyShortcut knows copy and cut with the shortcut key of this computer', () => {
  const e = (code, o = {}) => ({ code, metaKey: false, ctrlKey: false, ...o });
  assert.equal(isCopyShortcut(e('KeyC', { metaKey: true }), true), true);
  assert.equal(isCopyShortcut(e('KeyX', { metaKey: true }), true), true);
  assert.equal(isCopyShortcut(e('KeyC', { ctrlKey: true }), true), false);
  assert.equal(isCopyShortcut(e('KeyC', { ctrlKey: true }), false), true);
  assert.equal(isCopyShortcut(e('KeyV', { metaKey: true }), true), false);
  assert.equal(isCopyShortcut(e('KeyC'), true), false);
});
