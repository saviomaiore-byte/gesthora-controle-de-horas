import {test} from 'node:test';
import assert from 'node:assert/strict';
import {metricasDoDia} from '../src/dayMetrics.ts';
import {resumoDoDia, FAIXAS_DE_ADJETIVO} from '../src/daySummary.ts';

const t = (hhmmss) => `2026-10-22T${hhmmss}-03:00`;
const seg = (inicio, fim, segundos, key = 'app:code', label = 'Code') =>
  ({raw_start_at: t(inicio), raw_end_at: t(fim), accounted_seconds: segundos, context_key: key, context_label: label});
const reg = (horas, projeto) => ({horas_gastas: horas, status: 'finalizado', approval_status: 'aprovado', tipo: 'manual', projetos: {nome: projeto}});

// Detectado 8h00: Code 30min + 10min, Chrome 22 blocos de 20min separados por 6min.
const hm = (min) => `${String(Math.floor(min / 60)).padStart(2, '0')}:${String(min % 60).padStart(2, '0')}:00`;
const chrome = Array.from({length: 22}, (_, i) => seg(hm(600 + i * 26), hm(620 + i * 26), 1200, 'app:chrome', 'Chrome'));
const cheio = metricasDoDia({
  segmentos: [seg('09:00:00', '09:30:00', 1800), seg('09:40:00', '09:50:00', 600), ...chrome],
  registros: [reg(5, 'Alfa'), reg(1.48333333333, 'Beta')],
  pausas: [],
});

test('dia cheio rende as quatro frases, na ordem', () => {
  const frases = resumoDoDia(cheio);
  assert.equal(frases.length, 4);
  assert.match(frases[0], /^Dia longo e concentrado: 2 destinos receberam tempo, e Alfa ficou com 77%/);
  assert.match(frases[1], /6h29/);
  assert.match(frases[2], /30min/);
  assert.match(frases[3], /fora de atividade/);
});

test('captura sem registro nenhum vira convite, não elogio', () => {
  const m = metricasDoDia({segmentos: [seg('09:00:00', '10:00:00', 3600)], registros: [], pausas: []});
  const texto = resumoDoDia(m).join(' ');
  assert.match(texto, /nada com destino/i);
  assert.ok(!texto.match(/\bNaN\b/));
  assert.ok(!texto.includes('!'));
});

test('dia sem captura diz que o agente não registrou, e não inventa foco', () => {
  const m = metricasDoDia({segmentos: [], registros: [reg(2, 'Alfa')], pausas: []});
  const frases = resumoDoDia(m);
  assert.equal(frases.length, 1);
  assert.match(frases[0], /agente não registrou/i);
  assert.match(frases[0], /2h00/);
});

test('dia vazio não produz frase alguma', () => {
  assert.deepEqual(resumoDoDia(metricasDoDia({segmentos: [], registros: [], pausas: []})), []);
});

test('dia só com V1 não tem foco nem frase sobre ele', () => {
  const m = metricasDoDia({segmentos: [], registros: [], pausas: [],
    atividadesV1: [{first_seen_at: t('09:00:00'), last_seen_at: t('10:00:00'), detected_seconds: 3000}]});
  const frases = resumoDoDia(m);
  assert.ok(!frases.some(f => /bloco contínuo/.test(f)));
  assert.ok(frases.some(f => /fora de atividade/.test(f)));
});

test('registrado acima do detectado não vira erro nem percentual', () => {
  const m = metricasDoDia({segmentos: [seg('09:00:00', '10:00:00', 3600)], registros: [reg(2, 'Alfa')], pausas: []});
  const f = resumoDoDia(m).join(' ');
  assert.match(f, /mais que os 1h00 detectados/);
  assert.ok(!/sem destino/.test(f));
});

test('sem tempo fora de atividade a frase de dispersão some', () => {
  const m = metricasDoDia({segmentos: [seg('09:00:00', '10:00:00', 3600)], registros: [reg(1, 'Alfa')], pausas: []});
  const frases = resumoDoDia(m);
  assert.ok(!frases.some(f => /fora de atividade/.test(f)));
  assert.ok(frases.some(f => /Todo o tempo detectado/.test(f)));
});

test('vocabulário não julga e o adjetivo vem das faixas nomeadas', () => {
  assert.ok(!resumoDoDia(cheio).join(' ').match(/ocios|perdid|desperdi/i));
  assert.ok(FAIXAS_DE_ADJETIVO.duracao.length >= 2 && FAIXAS_DE_ADJETIVO.participacao.length >= 2);
});

test('destino de zero hora não conta como destino que recebeu tempo', () => {
  const m = metricasDoDia({segmentos: [seg('09:00:00', '10:00:00', 3600)], registros: [reg(5, 'GestHora'), reg(0, 'PDF Splitter')], pausas: []});
  const f = resumoDoDia(m)[0];
  assert.match(f, /todo o tempo registrado foi para GestHora/);
  assert.ok(!/2 destinos|0%/.test(f));
});

test('só destinos de zero hora: sem frase de concentração', () => {
  const m = metricasDoDia({segmentos: [seg('09:00:00', '10:00:00', 3600)], registros: [reg(0, 'PDF Splitter')], pausas: []});
  const frases = resumoDoDia(m);
  assert.ok(!frases.some(f => /^Dia /.test(f)));
  assert.ok(frases.some(f => /nada com destino/.test(f)));
});

test('fora de atividade curto ainda é dito, em segundos', () => {
  const m = metricasDoDia({segmentos: [seg('09:00:00', '09:10:00', 555)], registros: [], pausas: []});
  assert.ok(resumoDoDia(m).some(f => /45s ficaram fora de atividade/.test(f)));
});
