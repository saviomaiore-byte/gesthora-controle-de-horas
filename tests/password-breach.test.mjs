import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {senhaVazada, SenhaVazadaError, mensagemSenhaRecusada} from '../src/passwordBreach.ts';

const sha1 = s => createHash('sha1').update(s).digest('hex').toUpperCase();

function fakeFetch(body, {ok = true, status = 200} = {}) {
  const calls = [];
  const fn = async (url, init) => { calls.push({url, init}); return {ok, status, text: async () => body}; };
  fn.calls = calls;
  return fn;
}

test('only the 5-char hash prefix leaves the browser (k-anonymity), with padding', async () => {
  const hash = sha1('senha-qualquer');
  const fetchImpl = fakeFetch('');
  await senhaVazada('senha-qualquer', fetchImpl);
  assert.equal(fetchImpl.calls.length, 1);
  assert.equal(fetchImpl.calls[0].url, `https://api.pwnedpasswords.com/range/${hash.slice(0, 5)}`);
  assert.ok(!fetchImpl.calls[0].url.includes(hash.slice(5)), 'suffix must not be sent');
  assert.equal(fetchImpl.calls[0].init.headers['Add-Padding'], 'true');
});

test('returns the breach count when the suffix is listed', async () => {
  const hash = sha1('password123');
  const body = `0000000000000000000000000000000000A:3\r\n${hash.slice(5)}:251682\r\nFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF:1`;
  assert.equal(await senhaVazada('password123', fakeFetch(body)), 251682);
});

test('suffix match is case-insensitive', async () => {
  const hash = sha1('abc');
  assert.equal(await senhaVazada('abc', fakeFetch(`${hash.slice(5).toLowerCase()}:7`)), 7);
});

test('returns 0 when not listed, and ignores padding rows with count 0', async () => {
  const hash = sha1('uma-senha-bem-unica-7f3k');
  const body = `${hash.slice(5)}:0\r\n0000000000000000000000000000000000A:12`;
  assert.equal(await senhaVazada('uma-senha-bem-unica-7f3k', fakeFetch(body)), 0);
});

test('fails open (null) on network error or non-2xx, so the check never locks users out', async () => {
  assert.equal(await senhaVazada('x', async () => { throw new Error('offline'); }), null);
  assert.equal(await senhaVazada('x', fakeFetch('', {ok: false, status: 503})), null);
});

test('empty password is not checked', async () => {
  const fetchImpl = fakeFetch('');
  assert.equal(await senhaVazada('', fetchImpl), null);
  assert.equal(fetchImpl.calls.length, 0);
});

test('SenhaVazadaError carries a Portuguese, actionable message', () => {
  const e = new SenhaVazadaError(1000);
  assert.ok(e instanceof Error);
  assert.match(e.message, /vazamentos/);
  assert.match(e.message, /outra senha/);
});

test('translates Supabase weak_password errors; ignores unrelated errors', () => {
  assert.match(mensagemSenhaRecusada(new SenhaVazadaError(5)), /vazamentos/);
  assert.match(mensagemSenhaRecusada({code: 'weak_password', reasons: ['pwned'], message: 'x'}), /vazamentos/);
  assert.match(mensagemSenhaRecusada({code: 'weak_password', reasons: ['length'], message: 'x'}), /curta/);
  assert.match(mensagemSenhaRecusada({code: 'weak_password', reasons: ['characters'], message: 'x'}), /maiúsculas/);
  assert.match(mensagemSenhaRecusada({code: 'weak_password', reasons: [], message: 'x'}), /fraca/);
  assert.equal(mensagemSenhaRecusada(new Error('Invalid login credentials')), null);
  assert.equal(mensagemSenhaRecusada(null), null);
});
