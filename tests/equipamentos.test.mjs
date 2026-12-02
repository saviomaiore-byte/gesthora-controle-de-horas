import {test} from 'node:test';
import assert from 'node:assert/strict';
import {modeloLimpo,pendencias,porPessoa,grupos} from '../src/equipamentos.ts';

const eq=x=>({id:'x',nome:'Item',tipo:'Monitor',marca_modelo:'Logitech',numero_serie:'S1',observacao:null,status:'uso',responsavel_id:null,responsavel_nome:'Ana',departments:{name:'Fiscal'},...x});

test('item completo não tem pendência',()=>assert.deepEqual(pendencias(eq({})),[]));
test('aponta série e modelo que faltam',()=>{
 assert.deepEqual(pendencias(eq({numero_serie:null})),['falta S/N']);
 assert.deepEqual(pendencias(eq({numero_serie:' ',marca_modelo:null})),['falta modelo','falta S/N']);
 assert.deepEqual(pendencias(eq({marca_modelo:'Acer (modelo a conferir)'})),['falta modelo']);
});
test('mouse, teclado e headset não cobram S/N',()=>{
 assert.deepEqual(pendencias(eq({tipo:'Headset',numero_serie:null})),[]);
 assert.deepEqual(pendencias(eq({tipo:'Teclado',numero_serie:null})),[]);
 assert.deepEqual(pendencias(eq({tipo:'Mouse',numero_serie:null})),[]);
 assert.deepEqual(pendencias(eq({tipo:' mouse ',numero_serie:null,marca_modelo:null})),['falta modelo']);
});
test('só a marca basta',()=>assert.deepEqual(pendencias(eq({marca_modelo:'Logitech'})),[]));
test('item lido só pelo receptor pede conferência',()=>assert.deepEqual(
 pendencias(eq({observacao:'Lido pelo receptor USB sem fio, que não identifica o aparelho; conferir se existe e completar modelo e S/N.'})),['conferir se existe']));
test('descartado não cobra pendência',()=>assert.deepEqual(pendencias(eq({status:'baixado',numero_serie:null})),[]));
test('modelo some com o aviso entre parênteses e cai para o nome',()=>{
 assert.equal(modeloLimpo(eq({marca_modelo:'Acer (modelo a conferir)'})),'Acer');
 assert.equal(modeloLimpo(eq({marca_modelo:null,nome:'Notebook Dell'})),'Notebook Dell');
 assert.equal(modeloLimpo(eq({marca_modelo:null,tipo:'Monitor',nome:'Monitor (modelo a conferir)'})),'modelo não informado');
 assert.equal(modeloLimpo(eq({marca_modelo:'Logitech USB (046D:0A8F)'})),'Logitech USB');
 assert.equal(modeloLimpo(eq({marca_modelo:'Logitech · M/N M-R0037'})),'Logitech M-R0037');
 assert.equal(modeloLimpo(eq({marca_modelo:'Logitech · P/N 810-005155'})),'Logitech 810-005155');
});
test('agrupa por pessoa, em ordem alfabética, itens sempre na mesma ordem',()=>{
 const r=porPessoa([
  eq({id:'1',tipo:'Headset',responsavel_nome:'Bia'}),eq({id:'2',tipo:'Notebook',responsavel_nome:'Bia'}),
  eq({id:'3',tipo:'Monitor',responsavel_nome:'Bia'}),eq({id:'4',responsavel_nome:'Álvaro'}),
  eq({id:'5',status:'estoque',responsavel_nome:null}),eq({id:'6',tipo:'Celular',responsavel_nome:'Bia'}),
 ]);
 assert.deepEqual(r.map(p=>[p.nome,p.setor,p.itens.map(i=>i.id).join('')]),[['Álvaro','Fiscal','4'],['Bia','Fiscal','2316']]);
});
test('homônimos com login diferente não se misturam',()=>assert.equal(
 porPessoa([eq({id:'1',responsavel_id:'a'}),eq({id:'2',responsavel_id:'b'}),eq({id:'3'})]).length,3));
test('estoque agrupa os iguais e separa situações',()=>{
 const m=x=>eq({tipo:'Monitor',status:'estoque',responsavel_nome:null,...x});
 const r=grupos([m({id:'1',marca_modelo:'Dell P1'}),m({id:'2',marca_modelo:'Acer (modelo a conferir)'}),m({id:'3',marca_modelo:'Dell P1'}),m({id:'4',marca_modelo:'Dell P1',status:'manutencao'}),eq({id:'5'})],'estoque');
 assert.deepEqual(r.map(g=>[g.tipo,g.modelo,g.itens.length]),[['Monitor','Acer',1],['Monitor','Dell P1',2]]);
});
