import {test} from 'node:test';
import assert from 'node:assert/strict';
import {enderecoReal,nomeDaTela,telasDoKomunic} from '../src/komunic.ts';

const K='https://app.komunic.net';
test('volta ao endereço que abre no Komunic',()=>{
 assert.equal(enderecoReal(K+'/newchat/chat/94'),K+'/newchat?chat=94');
 assert.equal(enderecoReal(K+'/contacts'),K+'/contacts');
 assert.equal(enderecoReal('https://outro.com/newchat/chat/94'),'https://outro.com/newchat/chat/94');
});
test('nome das telas',()=>{
 assert.equal(nomeDaTela(K+'/newchat/chat/94'),'Chat 94');
 assert.equal(nomeDaTela(K+'/newchat'),'Chat sem conversa aberta');
 assert.equal(nomeDaTela(K+'/chat/queue'),'Fila');
 assert.equal(nomeDaTela(K+'/algo-novo'),'/algo-novo');
});
test('soma a mesma tela de computadores diferentes, maior primeiro, só Komunic',()=>assert.deepEqual(
 telasDoKomunic([
  {source_url:K+'/newchat/chat/94',active_seconds:60},{source_url:K+'/newchat/chat/94',active_seconds:'30.5'},
  {source_url:K+'/newchat/chat/18',active_seconds:200},{source_url:'https://x.com/newchat/chat/1',active_seconds:999},
  {source_url:K+'.golpe.com/newchat/chat/7',active_seconds:999},
 ]).map(t=>[t.nome,t.segundos]),[['Chat 18',200],['Chat 94',90.5]]));
