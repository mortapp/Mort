import assert from 'node:assert/strict';
import test from 'node:test';

const deleted = 'rakjydmgwwgtdislanbt';
const production = 'https://jxbnrkasktbhtiujkhay.supabase.co';

function resolve(url, target) {
  if (url.includes(deleted)) throw new Error('deleted');
  if (target === 'local') {
    const host = new URL(url).hostname;
    if (!['localhost', '127.0.0.1'].includes(host)) throw new Error('local');
    return url;
  }
  if (url !== production) throw new Error('wrong');
  return url;
}

test('production QA still requires the live project URL', () => {
  assert.equal(resolve(production, undefined), production);
  assert.throws(() => resolve('http://127.0.0.1:54321', undefined));
});

test('local QA accepts only loopback URLs', () => {
  assert.equal(resolve('http://127.0.0.1:54321', 'local'), 'http://127.0.0.1:54321');
  assert.throws(() => resolve(production, 'local'));
});

test('QA refuses the deleted project', () => {
  assert.throws(() => resolve(`https://${deleted}.supabase.co`, 'local'));
});
