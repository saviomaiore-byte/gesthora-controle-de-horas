import {test} from 'node:test';
import assert from 'node:assert/strict';
import {paginasDaExtensao} from '../scripts/extension-html.mjs';

// A CSP padrão do Manifest V3 bloqueia qualquer <script> inline nas páginas da
// extensão. O build precisa levar esse código para arquivos .js.
const appHtml = `<!doctype html><html><head>
  <script>
    document.documentElement.setAttribute('data-hc-theme', 'blue');
  </script>
  <script type="module" crossorigin src="./assets/index-abc.js"></script>
  <link rel="stylesheet" href="./assets/index-def.css">
</head><body><div id="root"></div></body></html>`;

test('nenhuma página da extensão fica com script inline', () => {
  const r = paginasDaExtensao(appHtml);
  for (const html of [r.appIndex, r.options]) {
    assert.equal([...html.matchAll(/<script(?![^>]*\bsrc=)[^>]*>/g)].length, 0, html);
  }
});

test('o código do tema vai para arquivos carregados antes do módulo', () => {
  const r = paginasDaExtensao(appHtml);
  assert.match(r.temaJs, /data-hc-theme/);
  assert.ok(r.appIndex.indexOf('src="./tema.js"') < r.appIndex.indexOf('index-abc.js'));
  assert.match(r.optionsBootJs, /data-hc-theme/);
  assert.ok(r.options.indexOf('src="./options-boot.js"') < r.options.indexOf('index-abc.js'));
});

test('a página de opções abre direto no painel e aponta os assets para app/', () => {
  const r = paginasDaExtensao(appHtml);
  assert.match(r.optionsBootJs, /if\(!location\.hash\)location\.hash="#\/minha-conta";/);
  assert.ok(r.optionsBootJs.indexOf('data-hc-theme') < r.optionsBootJs.indexOf('location.hash'));
  assert.match(r.options, /\.\/app\/assets\/index-abc\.js/);
  assert.match(r.options, /\.\/app\/assets\/index-def\.css/);
  assert.doesNotMatch(r.options, /"\.\/assets\//);
});
