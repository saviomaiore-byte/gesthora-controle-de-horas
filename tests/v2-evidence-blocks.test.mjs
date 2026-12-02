import { test } from 'node:test';
import assert from 'node:assert/strict';
import { aggregateByContext, packSequentially, packCapturedEntries, globalIdleGaps } from '../src/v2EvidenceBlocks.ts';

test('confirmed capture records share the reports sequential schedule, restart daily, and preserve timers',()=>{
 const entry=(id,start,hours,extra={})=>({id,data:'2026-10-21',hora_inicio:start,horas_gastas:hours,capture_bucket_id:id,timer_session_id:null,...extra});
 const rows=[entry('b','2026-10-21T10:34:00Z',0.5),entry('a','2026-10-21T10:20:00Z',1),
  entry('timer','2026-10-21T10:40:00Z',2,{timer_session_id:'timer'}),
  entry('manual','2026-10-21T10:40:00Z',2,{capture_bucket_id:null}),
  entry('tomorrow','2026-10-22T11:00:00Z',1,{data:'2026-10-22'})];
 const original=structuredClone(rows),packed=packCapturedEntries(rows);
 assert.equal(packed.get('a').start_at,'2026-10-21T10:20:00.000Z');
 assert.equal(packed.get('a').end_at,packed.get('b').start_at);
 assert.equal(packed.get('b').end_at,'2026-10-21T11:50:00.000Z');
 assert.equal(packed.get('tomorrow').start_at,'2026-10-22T11:00:00.000Z');
 assert.equal(packed.has('timer'),false);assert.equal(packed.has('manual'),false);
 assert.deepEqual(rows,original);
});

function seg(context_key, start, end, accounted_seconds) {
  return { context_key, raw_start_at: start, raw_end_at: end, accounted_seconds };
}

test('aggregateByContext: um único segmento vira um cartão', () => {
  const blocks = aggregateByContext([seg('claude', '2026-10-20T08:11:00Z', '2026-10-20T10:00:00Z', 6540)]);
  assert.deepEqual(blocks, [{ context_key: 'claude', start_at: '2026-10-20T08:11:00Z', end_at: '2026-10-20T08:11:00Z', accounted_seconds: 6540, last_seen_at: '2026-10-20T10:00:00Z' }]);
});

test('aggregateByContext: last_seen_at é o fim real mais tardio entre todas as visitas', () => {
  const blocks = aggregateByContext([
    seg('claude', '2026-10-20T07:30:00Z', '2026-10-20T08:20:00Z', 1800),
    seg('claude', '2026-10-20T09:30:00Z', '2026-10-20T09:55:00Z', 1500),
  ]);
  assert.equal(blocks[0].last_seen_at, '2026-10-20T09:55:00Z');
});

test('aggregateByContext: voltar pro mesmo contexto soma no cartão existente, não cria outro', () => {
  const blocks = aggregateByContext([
    seg('claude', '2026-10-20T07:30:00Z', '2026-10-20T08:20:00Z', 1800),
    seg('vscode', '2026-10-20T07:35:00Z', '2026-10-20T07:45:00Z', 300),
    seg('claude', '2026-10-20T09:30:00Z', '2026-10-20T09:55:00Z', 1500),
  ]);
  assert.equal(blocks.length, 2);
  const claude = blocks.find(b => b.context_key === 'claude');
  assert.equal(claude.accounted_seconds, 3300);
  assert.equal(claude.start_at, '2026-10-20T07:30:00Z');
});

test('aggregateByContext: ordena pela primeira vez que cada contexto apareceu', () => {
  const blocks = aggregateByContext([
    seg('vscode', '2026-10-20T07:35:00Z', '2026-10-20T07:45:00Z', 300),
    seg('claude', '2026-10-20T07:30:00Z', '2026-10-20T08:20:00Z', 1800),
  ]);
  assert.deepEqual(blocks.map(b => b.context_key), ['claude', 'vscode']);
});

test('aggregateByContext: lista vazia retorna lista vazia', () => {
  assert.deepEqual(aggregateByContext([]), []);
});

test('packSequentially: encaixa os blocos um atrás do outro, sem buraco, usando só o tempo contabilizado', () => {
  // Exemplo do usuário: Claude ativo de verdade 07:30-08:20 (30min contados no
  // total, incluindo quando ele volta depois), VS Code ativo de verdade
  // 07:35-07:45 (5min). O horário real tem furos e sobreposição; o encaixado
  // não deve ter nenhum dos dois, e o Claude deve "crescer" num cartão só.
  const aggregated = aggregateByContext([
    seg('claude', '2026-10-20T07:30:00Z', '2026-10-20T08:20:00Z', 1800),
    seg('vscode', '2026-10-20T07:35:00Z', '2026-10-20T07:45:00Z', 300),
    seg('claude', '2026-10-20T09:30:00Z', '2026-10-20T09:55:00Z', 1500),
  ]);
  const packed = packSequentially(aggregated);
  assert.deepEqual(packed.map(b => [b.context_key, b.start_at, b.end_at]), [
    ['claude', '2026-10-20T07:30:00.000Z', '2026-10-20T08:25:00.000Z'],
    ['vscode', '2026-10-20T08:25:00.000Z', '2026-10-20T08:30:00.000Z'],
  ]);
  // accounted_seconds não muda, só o horário.
  assert.deepEqual(packed.map(b => b.accounted_seconds), [3300, 300]);
});

test('packSequentially: bloco único mantém o início real', () => {
  const packed = packSequentially([
    { context_key: 'claude', start_at: '2026-10-20T07:30:00Z', end_at: '2026-10-20T07:30:00Z', accounted_seconds: 1800 },
  ]);
  assert.equal(packed[0].start_at, '2026-10-20T07:30:00.000Z');
  assert.equal(packed[0].end_at, '2026-10-20T08:00:00.000Z');
});

test('packSequentially: lista vazia retorna lista vazia', () => {
  assert.deepEqual(packSequentially([]), []);
});

test('packSequentially: não modifica o array original', () => {
  const original = [{ context_key: 'claude', start_at: '2026-10-20T07:30:00Z', end_at: '2026-10-20T07:30:00Z', accounted_seconds: 1800 }];
  const snapshot = JSON.stringify(original);
  packSequentially(original);
  assert.equal(JSON.stringify(original), snapshot);
});

test('packSequentially: três contextos em sequência, cada um começa onde o anterior parou', () => {
  const packed = packSequentially([
    { context_key: 'a', start_at: '2026-10-20T09:00:00Z', end_at: '2026-10-20T09:00:00Z', accounted_seconds: 600 },
    { context_key: 'b', start_at: '2026-10-20T09:05:00Z', end_at: '2026-10-20T09:05:00Z', accounted_seconds: 120 },
    { context_key: 'c', start_at: '2026-10-20T09:20:00Z', end_at: '2026-10-20T09:20:00Z', accounted_seconds: 60 },
  ]);
  assert.deepEqual(packed.map(b => b.start_at), ['2026-10-20T09:00:00.000Z', '2026-10-20T09:10:00.000Z', '2026-10-20T09:12:00.000Z']);
  assert.deepEqual(packed.map(b => b.end_at), ['2026-10-20T09:10:00.000Z', '2026-10-20T09:12:00.000Z', '2026-10-20T09:13:00.000Z']);
});

test('globalIdleGaps: um único segmento não tem buraco nenhum', () => {
  assert.deepEqual(globalIdleGaps([{ raw_start_at: '2026-10-20T10:00:00Z', raw_end_at: '2026-10-20T10:30:00Z' }]), []);
});

test('globalIdleGaps: lista vazia não tem buraco nenhum', () => {
  assert.deepEqual(globalIdleGaps([]), []);
});

test('globalIdleGaps: segmentos de contextos diferentes que se sobrepõem não geram buraco (trocou de app, não ficou parado)', () => {
  const gaps = globalIdleGaps([
    { raw_start_at: '2026-10-20T10:00:00Z', raw_end_at: '2026-10-20T10:30:00Z' },
    { raw_start_at: '2026-10-20T10:10:00Z', raw_end_at: '2026-10-20T10:20:00Z' },
  ]);
  assert.deepEqual(gaps, []);
});

test('globalIdleGaps: buraco menor que 10min é ritmo normal de trabalho, não vira pausa', () => {
  const gaps = globalIdleGaps([
    { raw_start_at: '2026-10-21T10:30:00Z', raw_end_at: '2026-10-21T11:00:00Z' },
    { raw_start_at: '2026-10-21T11:08:00Z', raw_end_at: '2026-10-21T11:15:00Z' }, // buraco de 8min
  ]);
  assert.deepEqual(gaps, []);
});

test('globalIdleGaps: buraco de verdade é o intervalo em que nenhum segmento de nenhum contexto cobre', () => {
  const gaps = globalIdleGaps([
    { raw_start_at: '2026-10-21T10:30:00Z', raw_end_at: '2026-10-21T11:00:00Z' }, // 07:30-08:00 local
    { raw_start_at: '2026-10-21T13:00:00Z', raw_end_at: '2026-10-21T13:05:00Z' }, // 10:00-10:05 local
  ]);
  assert.deepEqual(gaps, [{ start_at: '2026-10-21T11:00:00Z', end_at: '2026-10-21T13:00:00Z' }]);
});

test('packSequentially: pausa de almoço de verdade aparece no encaixe, no horário real que durou', () => {
  // Exemplo do usuário: ativo até 12:00 (09:00 em disco, horário local -03:00),
  // ninguém mexe em nada até voltar a ficar ativo às 12:55 — o horário de
  // volta varia dia a dia, não é fixo, e isso tem que continuar funcionando
  // mesmo sem configurar nenhum horário de almoço.
  const allSegments = [
    seg('claude', '2026-10-21T14:30:00Z', '2026-10-21T15:00:00Z', 1800), // 11:30-12:00 local
    seg('vscode', '2026-10-21T15:55:00Z', '2026-10-21T16:10:00Z', 900),  // 12:55-13:10 local
  ];
  const idleGaps = globalIdleGaps(allSegments);
  const packed = packSequentially(aggregateByContext(allSegments), idleGaps);
  assert.deepEqual(packed.map(b => [b.context_key, b.start_at, b.end_at]), [
    ['claude', '2026-10-21T14:30:00.000Z', '2026-10-21T15:00:00.000Z'],
    // vscode recomeça às 12:55 de verdade (15:55 UTC), não logo em seguida ao claude.
    ['vscode', '2026-10-21T15:55:00.000Z', '2026-10-21T16:10:00.000Z'],
  ]);
});

test('packSequentially: sem pausa real (sempre teve algo ativo), continua encaixando sem buraco', () => {
  const allSegments = [
    seg('claude', '2026-10-21T14:30:00Z', '2026-10-21T15:00:00Z', 1800),
    seg('vscode', '2026-10-21T14:45:00Z', '2026-10-21T15:05:00Z', 1200), // sobrepõe o claude, sem buraco real
  ];
  const idleGaps = globalIdleGaps(allSegments);
  const packed = packSequentially(aggregateByContext(allSegments), idleGaps);
  assert.deepEqual(packed.map(b => [b.context_key, b.start_at, b.end_at]), [
    ['claude', '2026-10-21T14:30:00.000Z', '2026-10-21T15:00:00.000Z'],
    ['vscode', '2026-10-21T15:00:00.000Z', '2026-10-21T15:20:00.000Z'],
  ]);
});

test('packSequentially: pausa real continua detectada mesmo quando o mesmo app aparece antes E depois dela (bug real: Edge usado de manhã e de novo à tarde escondia o almoço)', () => {
  const allSegments = [
    seg('edge', '2026-10-21T13:00:00Z', '2026-10-21T13:10:00Z', 600),   // 10:00-10:10 local, 1ª aparição
    seg('mail', '2026-10-21T13:10:00Z', '2026-10-21T13:12:00Z', 120),   // 10:10-10:12 local
    // pausa real de 1h: 10:12-11:12 local (13:12-14:12 UTC), ninguém mexe em nada
    seg('edge', '2026-10-21T14:12:00Z', '2026-10-21T14:15:00Z', 180),   // 11:12-11:15 local, Edge volta (revisita o próprio cartão)
    seg('newapp', '2026-10-21T14:20:00Z', '2026-10-21T14:25:00Z', 300), // 11:20-11:25 local, contexto NUNCA visto antes do almoço
  ];
  const idleGaps = globalIdleGaps(allSegments);
  const packed = packSequentially(aggregateByContext(allSegments), idleGaps);
  const edge = packed.find(b => b.context_key === 'edge'), newapp = packed.find(b => b.context_key === 'newapp');
  // Edge cresce num cartão só, começando na 1ª aparição, com as DUAS visitas somadas (780s).
  assert.equal(edge.start_at, '2026-10-21T13:00:00.000Z');
  assert.equal(edge.accounted_seconds, 780);
  // newapp não pode vir colado logo depois do mail: a pausa real de 1h tem
  // que aparecer entre eles, senão o almoço "desaparece" do encaixe.
  assert.equal(newapp.start_at, '2026-10-21T14:15:00.000Z');
  assert.equal(newapp.end_at, '2026-10-21T14:20:00.000Z');
});

test('aggregateByContext: sem idleGaps (comportamento de sempre), contexto revisitado some num cartão só mesmo atravessando um buraco real', () => {
  // Mesmo cenário do bug real de PDF_SPLITTER (abaixo), mas sem passar
  // idleGaps pra aggregateByContext: continua agregando tudo num cartão só,
  // preservando o comportamento anterior pra quem não pede a divisão.
  const blocks = aggregateByContext([
    seg('vscode', '2026-10-26T13:02:00Z', '2026-10-26T14:42:00Z', 5000), // 10:02-11:42 local
    seg('vscode', '2026-10-26T15:52:00Z', '2026-10-26T16:12:00Z', 265),  // 12:52-13:12 local, depois do almoço
  ]);
  assert.equal(blocks.length, 1);
  assert.equal(blocks[0].accounted_seconds, 5265);
});

test('aggregateByContext: pausa real entre duas aparições do MESMO contexto vira dois cartões (bug real: PDF_SPLITTER - Visual Studio Code usado antes e depois do almoço virava um cartão só que atravessava o horário do almoço)', () => {
  const allSegments = [
    seg('vscode', '2026-10-26T13:02:00Z', '2026-10-26T14:42:00Z', 5000), // 10:02-11:42 local
    // pausa real de 70min: 11:42-12:52 local (14:42-15:52 UTC)
    seg('vscode', '2026-10-26T15:52:00Z', '2026-10-26T16:12:00Z', 265),  // 12:52-13:12 local, mesmo contexto de novo
  ];
  const idleGaps = globalIdleGaps(allSegments);
  const blocks = aggregateByContext(allSegments, idleGaps);
  assert.equal(blocks.length, 2);
  assert.equal(blocks[0].context_key, 'vscode');
  assert.equal(blocks[0].start_at, '2026-10-26T13:02:00Z');
  assert.equal(blocks[0].accounted_seconds, 5000);
  assert.equal(blocks[1].context_key, 'vscode');
  assert.equal(blocks[1].start_at, '2026-10-26T15:52:00Z');
  assert.equal(blocks[1].accounted_seconds, 265);
  // O tempo total continua o mesmo, só dividido em duas sessões reais.
  assert.equal(blocks[0].accounted_seconds + blocks[1].accounted_seconds, 5265);
});

test('packSequentially: contexto dividido em duas sessões reais (PDF_SPLITTER antes e depois do almoço) não engole mais a pausa dentro do próprio cartão', () => {
  const allSegments = [
    seg('vscode', '2026-10-26T13:02:00Z', '2026-10-26T14:42:00Z', 5000), // 10:02-11:42 local
    // pausa real de 70min: 11:42-12:52 local
    seg('vscode', '2026-10-26T15:52:00Z', '2026-10-26T16:12:00Z', 265),  // 12:52-13:12 local
  ];
  const idleGaps = globalIdleGaps(allSegments);
  const packed = packSequentially(aggregateByContext(allSegments, idleGaps), idleGaps);
  assert.equal(packed.length, 2);
  // 1ª sessão: mantém o início real, dura só os 5000s contados -- não
  // atravessa mais a pausa de almoço escondida no meio.
  assert.equal(packed[0].start_at, '2026-10-26T13:02:00.000Z');
  assert.equal(packed[0].end_at, '2026-10-26T14:25:20.000Z');
  // 2ª sessão: não vem colada logo em seguida da 1ª -- a pausa real de 70min
  // (14:42-15:52, o tempo em que ninguém mexeu em nada) entra no encaixe
  // entre as duas, exatamente como antes do fix fazia sumir.
  const pausaMs = new Date(packed[1].start_at).getTime() - new Date(packed[0].end_at).getTime();
  assert.equal(pausaMs / 60000, 70);
  assert.equal(packed[1].start_at, '2026-10-26T15:35:20.000Z');
  assert.equal(packed[1].end_at, '2026-10-26T15:39:45.000Z');
});

test('packSequentially: pausa parcialmente coberta por outro contexto conta só a parte realmente ociosa', () => {
  // Buraco real total seria 30min, mas um terceiro contexto cobre os 10
  // primeiros minutos — só os 20min finais são pausa de verdade.
  const allSegments = [
    seg('claude', '2026-10-21T14:00:00Z', '2026-10-21T14:10:00Z', 600),
    seg('whatsapp', '2026-10-21T14:10:00Z', '2026-10-21T14:20:00Z', 600),
    seg('vscode', '2026-10-21T14:40:00Z', '2026-10-21T14:50:00Z', 600),
  ];
  const idleGaps = globalIdleGaps(allSegments);
  const packed = packSequentially(aggregateByContext(allSegments), idleGaps);
  // claude: 14:00-14:10. whatsapp (encaixado): 14:10-14:20. Buraco real
  // 14:20-14:40 (20min) antes do vscode: 14:40-14:50.
  assert.deepEqual(packed.map(b => [b.context_key, b.start_at, b.end_at]), [
    ['claude', '2026-10-21T14:00:00.000Z', '2026-10-21T14:10:00.000Z'],
    ['whatsapp', '2026-10-21T14:10:00.000Z', '2026-10-21T14:20:00.000Z'],
    ['vscode', '2026-10-21T14:40:00.000Z', '2026-10-21T14:50:00.000Z'],
  ]);
});
