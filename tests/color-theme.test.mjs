import {test} from 'node:test';
import assert from 'node:assert/strict';
import {
  THEME_ORDER, THEME_LABELS, THEME_STORAGE_KEY, nextColorTheme, isColorTheme,
  readColorTheme, writeColorTheme, applyColorTheme,
} from '../src/colorTheme.ts';

test('a ordem do ciclo é exatamente a aprovada', () => {
  assert.deepEqual([...THEME_ORDER], ['blue', 'white', 'black']);
});

test('nextColorTheme percorre o ciclo e volta ao azul', () => {
  assert.equal(nextColorTheme('blue'), 'white');
  assert.equal(nextColorTheme('white'), 'black');
  assert.equal(nextColorTheme('black'), 'blue');
});

test('três avanços a partir de qualquer tema voltam à origem', () => {
  for (const start of THEME_ORDER) {
    let t = start;
    for (let i = 0; i < 3; i++) t = nextColorTheme(t);
    assert.equal(t, start, `ciclo de 3 a partir de ${start}`);
  }
});

test('nextColorTheme com valor desconhecido reinicia em azul', () => {
  // indexOf devolve -1; sem o módulo tratar isso, o ciclo travaria.
  assert.equal(nextColorTheme('bogus'), 'blue');
  assert.equal(nextColorTheme(undefined), 'blue');
});

test('isColorTheme rejeita o que não está na lista', () => {
  assert.equal(isColorTheme('blue'), true);
  for (const bad of ['azul', 'BLUE', '', null, undefined, 0, {}, 'blue ']) {
    assert.equal(isColorTheme(bad), false, `rejeitar ${JSON.stringify(bad)}`);
  }
});

test('preferência ausente resulta em azul', () => {
  assert.equal(readColorTheme({getItem: () => null}), 'blue');
});

test('preferência inválida resulta em azul', () => {
  for (const bad of ['azul', 'BLUE', '', 'null', 'red']) {
    assert.equal(readColorTheme({getItem: () => bad}), 'blue');
  }
});

test('preferência válida é devolvida', () => {
  assert.equal(readColorTheme({getItem: () => 'black'}), 'black');
});

test('storage que lança na leitura resulta em azul sem propagar', () => {
  const hostile = {getItem() { throw new Error('bloqueado'); }};
  assert.doesNotThrow(() => readColorTheme(hostile));
  assert.equal(readColorTheme(hostile), 'blue');
});

test('storage que lança na escrita não propaga', () => {
  const full = {setItem() { throw new Error('cota'); }};
  assert.doesNotThrow(() => writeColorTheme('black', full));
});

test('writeColorTheme grava sob a chave versionada', () => {
  const calls = [];
  writeColorTheme('white', {setItem: (k, v) => calls.push([k, v])});
  assert.deepEqual(calls, [[THEME_STORAGE_KEY, 'white']]);
});

test('a chave de armazenamento é a versionada acordada', () => {
  assert.equal(THEME_STORAGE_KEY, 'hour-counter-color-theme-v1');
});

test('cada tema tem um rótulo em português', () => {
  assert.deepEqual(THEME_LABELS, {
    blue: 'Azul', white: 'Creme', black: 'Preto',
  });
});

test('o rótulo acessível nomeia o tema atual e o próximo', () => {
  const label = (t) => `Tema atual: ${THEME_LABELS[t]}. Próximo: ${THEME_LABELS[nextColorTheme(t)]}`;
  assert.equal(label('blue'), 'Tema atual: Azul. Próximo: Creme');
  assert.equal(label('white'), 'Tema atual: Creme. Próximo: Preto');
  assert.equal(label('black'), 'Tema atual: Preto. Próximo: Azul');
});

test('cliques consecutivos avançam uma etapa cada, sem pular', () => {
  // Espelha o fluxo do GridApp: estado, atributo e storage saem sempre do
  // MESMO valor calculado, nunca de leituras independentes.
  let state = 'blue';
  const attrs = [];
  const writes = [];
  const click = () => {
    const next = nextColorTheme(state);
    state = next;
    attrs.push(next);
    writes.push(next);
  };
  for (let i = 0; i < 6; i++) click();
  const expected = ['white', 'black', 'blue', 'white', 'black', 'blue'];
  assert.deepEqual(attrs, expected);
  assert.deepEqual(writes, expected);
  assert.equal(state, 'blue');
});

test('applyColorTheme grava data-hc-theme no elemento raiz', () => {
  const attrs = {};
  const doc = {
    documentElement: {setAttribute: (k, v) => { attrs[k] = v; }},
    querySelector: () => ({content: ''}),
  };
  applyColorTheme('black', doc);
  assert.equal(attrs['data-hc-theme'], 'black');
});

test('applyColorTheme atualiza a meta theme-color', () => {
  const meta = {content: ''};
  const doc = {
    documentElement: {setAttribute: () => {}},
    querySelector: () => meta,
  };
  applyColorTheme('white', doc);
  assert.equal(meta.content, '#f3e9db');
});

test('applyColorTheme não quebra se a meta não existir', () => {
  const doc = {documentElement: {setAttribute: () => {}}, querySelector: () => null};
  assert.doesNotThrow(() => applyColorTheme('blue', doc));
});
