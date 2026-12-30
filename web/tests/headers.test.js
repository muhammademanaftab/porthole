const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const html = fs.readFileSync(path.join(__dirname, '..', 'index.html'), 'utf8');
const swift = fs.readFileSync(path.join(__dirname, '../../Sources/PortholeCore/WebRoutes.swift'), 'utf8');
const policy = Object.fromEntries(swift.match(/contentPolicy = "([^"]+)"/)[1].split('; ').map(rule => [rule.split(' ')[0], rule.split(' ').slice(1)]));

test('the policy the host sends allows what the page uses', () => {
  assert.deepEqual(policy['default-src'], ["'none'"]);
  for (const [, src] of html.matchAll(/<script src="([^"]+)"/g)) assert.ok(!src.includes(':'), src);
  assert.deepEqual(policy['script-src'], ["'self'", "'unsafe-inline'"]);
  assert.ok(html.includes('<style>') && policy['style-src'].includes("'unsafe-inline'"));
  assert.ok(html.includes('href="data:,"') && policy['img-src'].includes('data:'));
  assert.ok(html.includes('URL.createObjectURL') && policy['img-src'].includes('blob:'));
  for (const scheme of ["'self'", 'ws:', 'http:']) assert.ok(policy['connect-src'].includes(scheme), scheme);
});

test('the host tells pages of its own address where a visitor came from, which a tab opened from the list needs', () => {
  assert.ok(swift.includes('("Referrer-Policy", "same-origin")'));
});
