import {test} from 'node:test';
import assert from 'node:assert/strict';
import {loadDrafts, prefill, tituloDe, textoOrigem, detalheEmLinha} from '../src/descriptionDrafts.ts';

const draft = {context_key: 'site:x', title: 'T', detail: 'D', covered_until: 'c', generated_at: 'g'};
const db = reply => ({calls: [], rpc(name, args) { this.calls.push([name, args]); return Promise.resolve(reply); }});

test('prefill nunca sobrescreve o que a pessoa digitou ou apagou', () => {
  assert.equal(prefill('', 'auto', false), 'auto');
  assert.equal(prefill('meu texto', 'auto', true), 'meu texto');
  assert.equal(prefill('', 'auto', true), '');
  assert.equal(prefill('', undefined, false), '');
});

test('loadDrafts lê só o dia pedido e indexa por contexto', async () => {
  const fake = db({data: [draft], error: null});
  const map = await loadDrafts(fake, '2026-11-24');
  assert.deepEqual(fake.calls, [['my_activity_descriptions', {p_day: '2026-11-24'}]]);
  assert.equal(map.get('site:x').title, 'T');
});

test('falha ao carregar rascunhos não derruba a revisão', async () => {
  assert.equal((await loadDrafts(db({data: null, error: {message: 'x'}}), 'd')).size, 0);
  const quebrado = {rpc() { return Promise.reject(new Error('rede')); }};
  assert.equal((await loadDrafts(quebrado, 'd')).size, 0);
});

test('título: nome já escolhido, depois rascunho, depois captura', () => {
  assert.equal(tituloDe('Escolhido', draft, 'Captura'), 'Escolhido');
  assert.equal(tituloDe(null, draft, 'Captura'), 'T');
  assert.equal(tituloDe(null, {...draft, title: ''}, 'Captura'), 'Captura');
  assert.equal(tituloDe(null, undefined, 'Captura'), 'Captura');
});

test('a descrição automática não vira a linha de origem do registro', () => {
  const e = {detalhe: '97 min, entre 07:35 e 16:48\n- A (97 min)', approval_status: 'aprovado', modo: 'manual'};
  assert.equal(textoOrigem(e), 'Coleta automática');
  assert.equal(textoOrigem({...e, detalhe: 'nota curta'}), 'nota curta');
  assert.equal(textoOrigem({detalhe: null, approval_status: 'rascunho', modo: 'ponto'}), 'Cronômetro');
  assert.equal(textoOrigem({detalhe: '', approval_status: 'rascunho', modo: 'manual'}), 'Manual');
});

test('na lista da equipe a descrição cabe em uma linha', () => {
  assert.equal(detalheEmLinha('10 min\n- A (5 min)\n- B (5 min)'), '10 min · A (5 min) · B (5 min)');
  assert.equal(detalheEmLinha(null), '');
});
