import {test} from 'node:test';
import assert from 'node:assert/strict';
import {separarLoginKomunic,chaveBase,sugestao,decidir,tempoPorContexto,resumir,nomeDaChave} from '../src/productivity.ts';
import {faixasEmAtividade,segundosDe} from '../src/activityTotal.ts';

const t=h=>`2026-11-24T${h}-03:00`,ms=h=>Date.parse(t(h));
const base={inicio:ms('00:00:00'),fim:Date.parse('2026-11-25T00:00:00-03:00'),agora:ms('18:00:00'),v2:[],v1:[],cronometros:[],pausas:[]};
const regras=o=>new Map(Object.entries(o));
const v1=(h,k,s)=>({raw_start_at:t(h),context_key:k,accounted_seconds:s});
const v2=(a,b,k,x={})=>({raw_start_at:t(a),raw_end_at:t(b),context_key:k,...x});
const calc=(e,r={},proj=[])=>resumir(tempoPorContexto({...base,...e}),regras(r),new Set(proj));

test('chave base tira o sufixo do contexto',()=>{
 assert.equal(chaveBase('app:code.exe:hour-counter'),'app:code.exe');
 assert.equal(chaveBase('site:web.whatsapp.com'),'site:web.whatsapp.com');
 assert.equal(chaveBase('project:pactum'),'project:pactum');
});
test('sugestões',()=>{
 for(const k of ['app:code.exe','app:excel.exe','site:app.exemplo.com.br','site:cav.receita.fazenda.gov.br','site:127.0.0.1','site:localhost','site:10.1.1.161','site:192.168.0.9','site:172.20.0.1','site:portal.empresa.local','site:business.facebook.com','site:app.komunic.net','project:pactum'])assert.equal(sugestao(k),'produtivo',k);
 for(const k of ['app:explorer.exe','app:olk.exe','site:mail.google.com','site:google.com','site:web.whatsapp.com','app:whatsapp.root.exe'])assert.equal(sugestao(k),'neutro',k);
 for(const k of ['site:web.facebook.com','site:netflix.com','site:www.instagram.com'])assert.equal(sugestao(k),'improdutivo',k);
 for(const k of ['site:youtube.com','app:msedge.exe','site:naokomunic.net','site:exemplo.com','site:naofacebook.com','site:172.32.0.1','site:11.1.1.1','site:fakegov.br','site:gov.br.golpe.com'])assert.equal(sugestao(k),null,k);
});
test('ordem: regra da pessoa, projeto, sugestão, a classificar',()=>{
 const d=(k,r={},p=false)=>decidir(k,regras(r),p).classe;
 assert.equal(d('app:code.exe:x',{'app:code.exe':'improdutivo'},true),'improdutivo');
 assert.equal(d('site:youtube.com',{},true),'produtivo');
 assert.equal(d('app:code.exe:x'),'produtivo');
 assert.equal(d('site:youtube.com'),null);
});
test('subdomínio herda a regra; a mais específica vence',()=>{
 const r=regras({'site:exemplo.com':'neutro','site:app.exemplo.com':'produtivo'});
 assert.equal(decidir('site:outro.exemplo.com',r,false).classe,'neutro');
 assert.equal(decidir('site:x.app.exemplo.com',r,false).classe,'produtivo');
 assert.equal(decidir('site:naoexemplo.com',r,false).classe,null);
});
test('endereço IP não herda como se fosse domínio',()=>assert.equal(decidir('site:8.8.1.1',regras({'site:1.1':'improdutivo'}),false).classe,null));
test('soma das classes é igual ao relógio: V1 com minuto estourado e pausa',()=>{
 const e={v1:[v1('08:00:00','app:code.exe',50),v1('08:00:00','site:youtube.com',50),v1('08:01:00','app:code.exe',60),v1('09:00:00','app:excel.exe',60)],
  pausas:[{started_at:t('09:00:30'),ended_at:t('09:10:00')}]};
 const r=calc(e);
 assert.equal(r.total,segundosDe(faixasEmAtividade({...base,...e})));
 assert.equal(r.total,150);
 assert.equal(r.produtivo,30+60+30);
 assert.equal(r.aClassificar,30);
});
test('V2 sobreposto conta uma vez e soma igual ao relógio',()=>{
 const e={v2:[v2('08:00:00','09:00:00','app:code.exe'),v2('08:30:00','10:00:00','site:netflix.com')]};
 const r=calc(e);
 assert.equal(r.total,7200);assert.equal(r.total,segundosDe(faixasEmAtividade({...base,...e})));
 assert.deepEqual([r.produtivo,r.improdutivo],[3600,3600]);
});
test('V2 respeita os intervalos ativos e o projeto do trecho',()=>{
 const r=calc({v2:[v2('08:00:00','09:00:00','site:youtube.com',{raw_active_intervals:'{["2026-11-24 11:00:00+00","2026-11-24 11:10:00+00")}',review_projeto_id:'p1'})]});
 assert.deepEqual([r.total,r.produtivo],[600,600]);
});
test('cronômetro: onde há captura vale a captura; o resto é produtivo',()=>{
 const e={v2:[v2('08:00:00','09:00:00','site:netflix.com')],cronometros:[{hora_inicio:t('08:30:00'),hora_fim:t('10:00:00'),status:'finalizado'}]};
 const r=calc(e);
 assert.deepEqual([r.total,r.improdutivo,r.produtivo],[7200,3600,3600]);
 assert.equal(r.total,segundosDe(faixasEmAtividade({...base,...e})));
});
test('nota ignora o que falta classificar',()=>{
 const r=calc({v2:[v2('08:00:00','09:30:00','app:code.exe'),v2('09:30:00','10:00:00','site:netflix.com'),v2('10:00:00','10:10:00','site:youtube.com')]});
 assert.equal(r.nota,75);
});
test('mais de 30% sem classe: sem nota; exatamente 30%: com nota',()=>{
 assert.equal(calc({v2:[v2('08:00:00','08:07:00','app:code.exe'),v2('08:07:00','08:10:00','site:youtube.com')]}).nota,100);
 assert.equal(calc({v2:[v2('08:00:00','08:06:00','app:code.exe'),v2('08:06:00','08:10:00','site:youtube.com')]}).nota,null);
 assert.equal(calc({}).nota,null);
});
test('itens agrupados por programa, do maior para o menor, com a origem',()=>{
 const r=calc({v2:[v2('08:00:00','08:10:00','app:code.exe:a'),v2('08:10:00','08:30:00','app:code.exe:b'),v2('08:30:00','08:35:00','site:youtube.com')]},{'site:youtube.com':'improdutivo'});
 assert.deepEqual(r.itens.map(i=>[i.chave,i.segundos,i.classe,i.origem]),[['app:code.exe',1800,'produtivo','sugestao'],['site:youtube.com',300,'improdutivo','regra']]);
});
test('programa com parte em projeto mostra a parte, sem mudar a classe do resto',()=>{
 const r=calc({v2:[v2('08:00:00','08:10:00','app:msedge.exe',{projeto_id:'p'}),v2('08:10:00','08:30:00','app:msedge.exe')]});
 assert.deepEqual(r.itens.map(i=>[i.segundos,i.classe,i.segundosProjeto]),[[1800,null,600]]);
 assert.deepEqual([r.produtivo,r.aClassificar],[600,1200]);
});
test('contexto revisado com projeto no dia é produtivo',()=>assert.equal(calc({v1:[v1('08:00:00','site:youtube.com',60)]},{},['site:youtube.com']).produtivo,60));
test('nome legível',()=>{
 assert.equal(nomeDaChave('app:code.exe'),'VS Code');
 assert.equal(nomeDaChave('app:qualquer.exe'),'qualquer');
 assert.equal(nomeDaChave('site:youtube.com'),'youtube.com');
});
const K='site:app.komunic.net';
test('login do Komunic é neutro; o resto é produtivo e o total não muda',()=>{
 const r=resumir(separarLoginKomunic([{contexto:K,projeto:false,ms:600000}],60),regras({}),new Set());
 assert.deepEqual([r.total,r.produtivo,r.neutro],[600,540,60]);
 assert.deepEqual(r.itens.map(i=>[i.chave,i.segundos,i.classe]),[[K,600,'produtivo']]);
});
test('login maior que o tempo do relógio não cria tempo',()=>{
 const r=resumir(separarLoginKomunic([{contexto:K,projeto:false,ms:30000}],60),regras({}),new Set());
 assert.deepEqual([r.total,r.produtivo,r.neutro],[30,0,30]);
});
test('escolha da pessoa vale também para o login; projeto do dia não torna login produtivo',()=>{
 const t=separarLoginKomunic([{contexto:K,projeto:false,ms:600000}],60);
 assert.equal(resumir(t,regras({[K]:'improdutivo'}),new Set()).improdutivo,600);
 assert.deepEqual([resumir(t,regras({}),new Set([K])).produtivo,resumir(t,regras({}),new Set([K])).neutro],[540,60]);
});
test('sem login ou sem Komunic, nada muda',()=>{
 const t=[{contexto:'app:code.exe',projeto:false,ms:1000}];
 assert.deepEqual(separarLoginKomunic(t,60),t);
 assert.deepEqual(separarLoginKomunic([{contexto:K,projeto:false,ms:1000}],0),[{contexto:K,projeto:false,ms:1000}]);
});
