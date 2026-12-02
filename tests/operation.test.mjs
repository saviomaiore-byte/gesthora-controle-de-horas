import {test} from 'node:test';
import assert from 'node:assert/strict';
import {porChave,porUrl,total,dividir} from '../src/operation.ts';

const l=(context_key,measured_seconds,operated_seconds,source_url='')=>({context_key,measured_seconds,operated_seconds,source_url});
test('soma por programa, com contextos, telas e computadores diferentes',()=>{
 const m=porChave([l('app:code.exe:a',100,80),l('app:code.exe:b','50.5','10'),l('site:x.com',10,0,'https://x.com/1')]);
 assert.deepEqual(m.get('app:code.exe'),{medido:150.5,operado:90});
 assert.deepEqual(m.get('site:x.com'),{medido:10,operado:0});
});
test('por tela',()=>assert.deepEqual(porUrl([l('k',10,4,'u'),l('k',20,6,'u'),l('k',5,5)]).get('u'),{medido:30,operado:10}));
test('total',()=>assert.deepEqual(total([l('a',60,30),l('b',40,10)]),{medido:100,operado:40}));
test('divide o tempo mostrado quando quase tudo foi medido: a soma fecha',()=>{
 assert.deepEqual(dividir(600,{medido:590,operado:295}),{operando:300,visualizando:300,parcial:false});
 assert.deepEqual(dividir(500,{medido:1000,operado:250}),{operando:125,visualizando:375,parcial:false});
});
test('medição parcial mostra só o que foi medido',()=>assert.deepEqual(dividir(3600,{medido:600,operado:120}),{operando:120,visualizando:480,parcial:true}));
test('sem medição ou menos de 1 minuto não mostra',()=>{
 assert.equal(dividir(600,undefined),null);
 assert.equal(dividir(600,{medido:59,operado:59}),null);
 assert.equal(dividir(0,{medido:100,operado:10}),null);
});
test('operado nunca passa do medido',()=>assert.deepEqual(dividir(100,{medido:100,operado:130}),{operando:100,visualizando:0,parcial:false}));
