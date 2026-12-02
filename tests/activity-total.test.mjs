import {test} from 'node:test';
import assert from 'node:assert/strict';
import {faixasEmAtividade,segundosDe,lerMultirange,subtrair} from '../src/activityTotal.ts';

const t=h=>`2026-11-24T${h}-03:00`,ms=h=>Date.parse(t(h));
const base={inicio:ms('00:00:00'),fim:Date.parse('2026-11-25T00:00:00-03:00'),agora:ms('18:00:00'),v2:[],v1:[],cronometros:[],pausas:[]};
const total=x=>segundosDe(faixasEmAtividade({...base,...x}));
const v2=(a,b,i)=>({raw_start_at:t(a),raw_end_at:t(b),raw_active_intervals:i});
const cron=(a,b)=>({hora_inicio:a,hora_fim:b,status:b?'finalizado':'em_andamento'});

test('lê o multirange do Postgres',()=>assert.deepEqual(
 lerMultirange('{["2026-11-24 11:00:00+00","2026-11-24 11:01:00.5+00"),["2026-11-24 12:00:00+00","2026-11-24 12:00:30+00")}').map(([a,b])=>b-a),[60500,30000]));
test('multirange vazio não conta',()=>assert.equal(total({v2:[v2('08:00:00','09:00:00','{}')]}),0));
test('usa o tempo ativo, não a extensão do trecho',()=>assert.equal(
 total({v2:[v2('08:00:00','09:00:00','{["2026-11-24 11:00:00+00","2026-11-24 11:10:00+00")}')]}),600));
test('trechos sobrepostos contam uma vez',()=>assert.equal(total({v2:[v2('08:00:00','09:00:00'),v2('08:30:00','09:30:00')]}),5400));
test('V1 soma contextos do mesmo minuto até 60 s',()=>assert.equal(total({v1:[
 {raw_start_at:t('08:00:00'),accounted_seconds:40},{raw_start_at:t('08:00:00'),accounted_seconds:15},{raw_start_at:t('08:01:00'),accounted_seconds:60}]}),115));
test('cronômetro soma sem duplicar a captura',()=>assert.equal(total({v2:[v2('08:00:00','09:00:00')],cronometros:[cron(t('08:30:00'),t('10:00:00'))]}),7200));
test('cronômetro rodando vai até agora',()=>assert.equal(total({cronometros:[cron(t('17:00:00'),null)]}),3600));
test('pausa do agente sai da captura, não do cronômetro',()=>assert.equal(total({v2:[v2('08:00:00','10:00:00')],
 pausas:[{started_at:t('08:30:00'),ended_at:t('09:30:00')}],cronometros:[cron(t('09:00:00'),t('09:15:00'))]}),4500));
test('recorta no dia',()=>assert.equal(total({cronometros:[cron('2026-11-23T23:00:00-03:00',t('00:30:00'))]}),1800));
test('subtrair divide o trecho ao meio',()=>assert.deepEqual(subtrair([[0,10]],[[4,6]]),[[0,4],[6,10]]));
