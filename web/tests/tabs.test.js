const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const core = require('../porthole-core.js');

const html = fs.readFileSync(path.join(__dirname, '..', 'index.html'), 'utf8');
const channel = () => new BroadcastChannel(`${core.PASSWORD_CHANNEL}-test`);

test('a tab opened from the list gets the password from the list', async (t) => {
  const list = channel(), other = channel();
  t.after(() => { list.close(); other.close(); });
  core.answerPassword(list, () => 'p w&1');
  core.answerPassword(other, () => null);
  assert.equal(await core.askPassword(channel()), 'p w&1');
});

test('without a connected tab there is no password, and the page asks for it', async (t) => {
  const list = channel();
  t.after(() => list.close());
  assert.equal(await core.askPassword(channel(), 20), null);
  core.answerPassword(list, () => null);
  assert.equal(await core.askPassword(channel(), 20), null);
});

test('only a page of the same address counts as the list', () => {
  const here = 'http://10.0.1.52:7878';
  assert.equal(core.cameFromPage(`${here}/`, here), true);
  assert.equal(core.cameFromPage(`${here}/?win=7`, here), true);
  for (const other of ['', 'http://10.0.1.52:78781/', 'http://10.0.1.52/', 'https://10.0.1.52:7878/', 'http://example.com/http://10.0.1.52:7878/']) {
    assert.equal(core.cameFromPage(other, here), false, other);
  }
});

test('the page puts no password into a link, and only a connected password tab answers', () => {
  assert.equal(/#pw=/.test(html), false);
  assert.ok(html.includes('a.href = share ? PC.guestWindowLink(share, w.id) : PC.windowLink(w.id);'));
  assert.ok(html.includes("if (!share) PC.answerPassword(new BroadcastChannel(PC.PASSWORD_CHANNEL), () => live() ? sessionStorage.getItem('pw') : null);"));
  assert.ok(html.includes('else if (PC.cameFromPage(document.referrer, location.origin))'));
});
