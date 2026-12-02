import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {createHash} from 'node:crypto';

// A CSP do public/.htaccess libera o script de tema inline do index.html pelo
// hash. Se o script mudar sem atualizar o hash, a CSP bloquearia o tema.
const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');
const htaccess = readFileSync(new URL('../public/.htaccess', import.meta.url), 'utf8');

test('index.html é salvo com LF, como no build do deploy', () => {
  assert.ok(!html.includes('\r'), 'index.html contém CR; o hash do servidor seria outro');
});

test('cada script inline do index.html tem o hash liberado na CSP', () => {
  const scripts = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)].map(m => m[1]);
  assert.ok(scripts.length > 0);
  for (const body of scripts) {
    const hash = `'sha256-${createHash('sha256').update(body, 'utf8').digest('base64')}'`;
    assert.ok(htaccess.includes(hash), `hash ${hash} ausente do public/.htaccess`);
  }
});

test('a CSP aplicada impede embutir o site em iframe', () => {
  assert.match(htaccess, /Header always set Content-Security-Policy "[^"]*frame-ancestors 'none'/);
  assert.match(htaccess, /X-Frame-Options "DENY"/);
});

test('a CSP completa está aplicada (não só em relatório) e restringe scripts', () => {
  const aplicadas = [...htaccess.matchAll(/^\s*Header always set Content-Security-Policy "([^"]+)"/gm)].map(m => m[1]);
  assert.equal(aplicadas.length, 1, 'deve haver exatamente um cabeçalho Content-Security-Policy');
  assert.match(aplicadas[0], /default-src 'self'/);
  assert.match(aplicadas[0], /script-src 'self' 'sha256-/);
  assert.doesNotMatch(aplicadas[0], /script-src[^;]*'unsafe-inline'/);
  assert.doesNotMatch(htaccess, /^\s*Header always set Content-Security-Policy-Report-Only/m);
});
