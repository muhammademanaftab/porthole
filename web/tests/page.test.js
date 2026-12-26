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
    const page = { winId, hostWatch: core.createHostWatch(), hostP: null, listError: 'old', setLink() {}, send: (m) => asked.push(m.t),
      openWindow: () => asked.push('open'), requestList: () => asked.push('list until answered') };
    assert.equal(pagePart('hostArrived', page)({ identity: 'host', sid: 'PA_1' }), true);
    assert.deepEqual(asked, winId ? ['open', 'list until answered'] : ['list until answered']);
  }
});
