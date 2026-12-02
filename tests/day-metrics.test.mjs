import {test} from 'node:test';
import assert from 'node:assert/strict';
import {blocosContinuos, intervalosSemAtividade, metricasDoDia, CORTE_BLOCO_SEGUNDOS} from '../src/dayMetrics.ts';

// Todos os horários são do dia 2026-10-22 em São Paulo (-03:00).
const t = (hhmmss) => `2026-10-22T${hhmmss}-03:00`;
const utc = (hhmmss) => new Date(t(hhmmss)).toISOString();
const seg = (inicio, fim, segundos, key = 'app:code', label = 'Code') =>
  ({raw_start_at: t(inicio), raw_end_at: t(fim), accounted_seconds: segundos, context_key: key, context_label: label});
const vazio = {segmentos: [], registros: [], pausas: []};

test('o corte de bloco é de 5 minutos', () => {
  assert.equal(CORTE_BLOCO_SEGUNDOS, 300);
});

test('agrupa segmentos em blocos, cortando em 5 minutos de silêncio', () => {
  // dois colados (09:00-09:02), depois 6 min de intervalo (09:08)
  const blocos = blocosContinuos([
    seg('09:00:00', '09:01:00', 60),
    seg('09:01:00', '09:02:00', 60),
    seg('09:08:00', '09:09:00', 60),
  ]);
  assert.equal(blocos.length, 2);
  assert.equal(blocos[0].segundos, 120);
  assert.equal(blocos[0].inicio, t('09:00:00'));
  assert.equal(blocos[0].fim, t('09:02:00'));
  assert.equal(blocos[1].segundos, 60);
});

test('intervalo de exatamente 5 minutos ainda é o mesmo bloco', () => {
  const blocos = blocosContinuos([
    seg('09:00:00', '09:01:00', 60),
    seg('09:06:00', '09:07:00', 60),
  ]);
  assert.equal(blocos.length, 1);
  assert.equal(blocos[0].segundos, 120);
});

test('mostra a lacuna real entre capturas dentro de 07:30–17:48', () => {
  const intervalos = intervalosSemAtividade([
    seg('07:20:00', '11:30:00', 3600),
    seg('13:00:00', '17:55:00', 3600),
  ], [], '2026-10-22', new Date(t('18:00:00')));
  assert.deepEqual(intervalos, [{inicio:utc('11:30:00'), fim:utc('13:00:00'), segundos:5400}]);
});

test('lista apenas intervalos estritamente maiores que 10 minutos quando solicitado', () => {
  const intervalos = intervalosSemAtividade([
    seg('07:30:00', '08:00:00', 1800),
    seg('08:10:00', '08:20:00', 600),
    seg('08:30:01', '08:40:00', 599),
  ], [], '2026-10-22', new Date(t('18:00:00')), 600);
  assert.deepEqual(intervalos, [{inicio:utc('08:20:00'),fim:utc('08:30:01'),segundos:601}]);
});

test('pausa explícita não aparece como inatividade e capturas sobrepostas não geram lacunas', () => {
  const intervalos = intervalosSemAtividade([
    seg('09:00:00', '09:30:00', 1800),
    seg('09:15:00', '09:35:00', 1200),
    seg('10:30:00', '10:40:00', 600),
  ], [{started_at:t('09:50:00'),ended_at:t('10:10:00')}], '2026-10-22', new Date(t('18:00:00')));
  assert.deepEqual(intervalos, [
    {inicio:utc('09:35:00'),fim:utc('09:50:00'),segundos:900},
    {inicio:utc('10:10:00'),fim:utc('10:30:00'),segundos:1200},
  ]);
});

test('ordena por início antes de agrupar', () => {
  const blocos = blocosContinuos([
    seg('09:08:00', '09:09:00', 60),
    seg('09:00:00', '09:01:00', 60),
  ]);
  assert.equal(blocos.length, 2);
  assert.equal(blocos[0].inicio, t('09:00:00'));
});

test('um segmento isolado de poucos segundos vira bloco próprio', () => {
  const blocos = blocosContinuos([seg('09:00:00', '09:00:05', 5)]);
  assert.equal(blocos.length, 1);
  assert.equal(blocos[0].segundos, 5);
  const m = metricasDoDia({...vazio, segmentos: [seg('09:00:00', '09:00:05', 5)]});
  assert.equal(m.blocos.length, 1);
  assert.equal(m.detectadoSegundos, 5);
});

test('o maior foco é por contexto, não o maior bloco global', () => {
  // bloco global de 750s alternando site/code (code: 2 x 150s), depois um
  // bloco de 600s só em code, bem separado.
  const {foco, blocos} = metricasDoDia({...vazio, segmentos: [
    seg('09:00:00', '09:02:30', 150, 'site:x', 'X'),
    seg('09:02:30', '09:05:00', 150, 'app:code'),
    seg('09:05:00', '09:07:30', 150, 'site:x', 'X'),
    seg('09:07:30', '09:10:00', 150, 'app:code'),
    seg('09:10:00', '09:12:30', 150, 'site:x', 'X'),
    seg('10:00:00', '10:10:00', 600, 'app:code'),
  ]});
  assert.equal(Math.max(...blocos.map((b) => b.segundos)), 750);
  assert.equal(foco.contextKey, 'app:code');
  assert.equal(foco.segundos, 600);
  assert.equal(foco.totalNoDia, 900);
  assert.equal(foco.inicio, t('10:00:00'));
  assert.equal(foco.fim, t('10:10:00'));
});

test('contexto renomeado no meio do dia conta como um só, com o rótulo mais recente', () => {
  const m = metricasDoDia({...vazio, segmentos: [
    seg('09:00:00', '09:02:30', 150, 'site:x', 'Hour Counter'),
    seg('11:00:00', '11:02:30', 150, 'site:x', 'GestHora'),
  ]});
  assert.equal(m.contextosDistintos, 1);
  assert.deepEqual(m.contextos, [{contextKey: 'site:x', rotulo: 'GestHora', segundos: 300}]);
  assert.equal(m.foco.rotulo, 'GestHora');
});

test('conta trocas de contexto em ordem cronológica', () => {
  const m = metricasDoDia({...vazio, segmentos: [
    seg('09:02:00', '09:03:00', 60, 'b', 'B'),
    seg('09:00:00', '09:01:00', 60, 'a', 'A'),
    seg('09:01:00', '09:02:00', 60, 'a', 'A'),
    seg('09:03:00', '09:04:00', 60, 'a', 'A'),
  ]});
  // a, a, b, a -> duas trocas
  assert.equal(m.trocas, 2);
  assert.equal(m.contextosDistintos, 2);
  assert.equal(m.contextos[0].contextKey, 'a');
});

test('pausa aberta corta no fim da janela', () => {
  const m = metricasDoDia({
    ...vazio,
    segmentos: [seg('09:00:00', '10:00:00', 3000)],
    pausas: [{started_at: t('09:50:00'), ended_at: null}],
    agora: new Date(t('23:00:00')),
  });
  assert.equal(m.pausas.segundos, 600);
  assert.equal(m.pausas.quantidade, 1);
});

test('pausa aberta com agora dentro da janela corta em agora', () => {
  const m = metricasDoDia({
    ...vazio,
    segmentos: [seg('09:00:00', '10:00:00', 3000)],
    pausas: [{started_at: t('09:50:00'), ended_at: null}],
    agora: new Date(t('09:55:00')),
  });
  assert.equal(m.pausas.segundos, 300);
});

test('pausas sobrepostas ou fora da janela não contam duas vezes nem a mais', () => {
  const m = metricasDoDia({
    ...vazio,
    segmentos: [seg('09:00:00', '10:00:00', 3000)],
    pausas: [
      {started_at: t('09:10:00'), ended_at: t('09:20:00')},
      {started_at: t('09:15:00'), ended_at: t('09:30:00')},
      {started_at: t('08:00:00'), ended_at: t('08:30:00')},
    ],
  });
  assert.equal(m.pausas.segundos, 1200);
  assert.equal(m.pausas.quantidade, 2);
});

test('fora de atividade é janela menos detectado menos pausas', () => {
  const m = metricasDoDia({
    ...vazio,
    segmentos: [seg('09:00:00', '10:00:00', 2400)],
    pausas: [{started_at: t('09:30:00'), ended_at: t('09:40:00')}],
  });
  assert.equal(m.janela.segundos, 3600);
  assert.equal(m.foraDeAtividadeSegundos, 600);
});

test('dia sem captura não produz NaN nem porcentagem', () => {
  const m = metricasDoDia({...vazio});
  assert.equal(m.janela, null);
  assert.equal(m.aproveitamento, null);
  assert.equal(m.foraDeAtividadeSegundos, null);
  assert.equal(m.detectadoSegundos, 0);
  assert.equal(m.foco, null);
  assert.deepEqual(m.blocos, []);
  assert.deepEqual(m.pausas, {quantidade: 0, segundos: 0});
  for (const v of [m.registradoSegundos, m.semDestinoSegundos, m.trocas, m.contextosDistintos]) {
    assert.ok(Number.isFinite(v));
  }
});

test('dia sem captura mas com registro manual continua sem porcentagem', () => {
  const m = metricasDoDia({...vazio, registros: [
    {horas_gastas: 1, status: 'finalizado', approval_status: 'aprovado', tipo: 'projeto'},
  ]});
  assert.equal(m.registradoSegundos, 3600);
  assert.equal(m.aproveitamento, null);
  assert.equal(m.semDestinoSegundos, 0);
});

test('tempo registrado conta só finalizado e aprovado', () => {
  const reg = (horas, approval_status, status = 'finalizado') =>
    ({horas_gastas: horas, status, approval_status, tipo: 'projeto'});
  const m = metricasDoDia({...vazio, registros: [
    reg(1, 'aprovado'),
    reg(2, 'rascunho'),
    reg(3, 'rejeitado'),
    reg(4, 'aprovado', 'em_andamento'),
    reg(5, 'enviado'),
    {horas_gastas: 6, status: 'finalizado', tipo: 'projeto'},
    reg(7, null),
  ]});
  assert.equal(m.registradoSegundos, 3600);
});

test('aproveitamento e sem destino saem de registrado contra detectado', () => {
  const m = metricasDoDia({
    ...vazio,
    segmentos: [seg('09:00:00', '10:00:00', 3600)],
    registros: [{horas_gastas: 0.5, status: 'finalizado', approval_status: 'aprovado', tipo: 'projeto'}],
  });
  assert.equal(m.aproveitamento, 0.5);
  assert.equal(m.semDestinoSegundos, 1800);
});

test('destinos: projeto, depois cliente, depois Interno', () => {
  const reg = (horas, extra) => ({horas_gastas: horas, status: 'finalizado', approval_status: 'aprovado', tipo: 'projeto', ...extra});
  const m = metricasDoDia({...vazio, registros: [
    reg(1, {projetos: {nome: 'Alfa'}, clientes: {nome: 'Cli'}}),
    reg(1, {projetos: {nome: 'Alfa'}}),
    reg(1, {clientes: {nome: 'Cli'}}),
    reg(1, {projetos: null, clientes: null}),
  ]});
  assert.deepEqual(m.destinos, [
    {nome: 'Alfa', registros: 2, segundos: 7200, parte: 0.5},
    {nome: 'Cli', registros: 1, segundos: 3600, parte: 0.25},
    {nome: 'Interno', registros: 1, segundos: 3600, parte: 0.25},
  ]);
});

test('a soma dos blocos bate com o detectado dentro de 2s', () => {
  const m = metricasDoDia({...vazio, segmentos: [
    seg('09:00:00', '09:01:00', 60),
    seg('09:01:00', '09:03:00', 120, 'site:x', 'X'),
    seg('09:20:00', '09:20:07', 7),
    seg('11:00:00', '11:10:00', 600),
  ]});
  const soma = m.blocos.reduce((s, b) => s + b.segundos, 0);
  assert.equal(m.blocos.length, 3);
  assert.ok(Math.abs(soma - m.detectadoSegundos) <= 2);
});

test('dia só-V1 usa first/last_seen_at e detected_seconds, sem blocos nem foco', () => {
  const m = metricasDoDia({...vazio, atividadesV1: [
    {first_seen_at: t('09:00:00'), last_seen_at: t('10:00:00'), detected_seconds: 3600},
    {first_seen_at: t('14:00:00'), last_seen_at: t('14:30:00'), detected_seconds: 900},
  ]});
  assert.equal(m.detectadoSegundos, 4500);
  assert.deepEqual(m.blocos, []);
  assert.equal(m.foco, null);
  assert.ok(m.janela);
  assert.equal(m.janela.inicio, t('09:00:00'));
  assert.equal(m.janela.fim, t('14:30:00'));
  assert.equal(m.janela.segundos, 19800);
});

test('V1 é ignorado quando há segmentos', () => {
  const m = metricasDoDia({
    ...vazio,
    segmentos: [seg('09:00:00', '09:01:00', 60)],
    atividadesV1: [{first_seen_at: t('08:00:00'), last_seen_at: t('18:00:00'), detected_seconds: 9999}],
  });
  assert.equal(m.detectadoSegundos, 60);
  assert.equal(m.janela.inicio, t('09:00:00'));
});

test('registrado acima do detectado: aproveitamento passa de 1, sem destino não fica negativo', () => {
  const m = metricasDoDia({
    ...vazio,
    segmentos: [seg('09:00:00', '09:30:00', 1800)],
    registros: [{horas_gastas: 1, status: 'finalizado', approval_status: 'aprovado', tipo: 'manual'}],
  });
  assert.equal(m.aproveitamento, 2);
  assert.ok(m.aproveitamento > 1);
  assert.equal(m.semDestinoSegundos, 0);
});
