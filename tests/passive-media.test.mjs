import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {runInNewContext} from 'node:vm';
import {randomUUID} from 'node:crypto';

const source=readFileSync(new URL('../connector/browser-extension/passive-media.js',import.meta.url),'utf8');
function load(hostname,pathname){
 const messages=[];
 const buttons=[];
 const media=[];
 let tick=()=>{};
 const document={visibilityState:'visible',addEventListener(){},
  querySelectorAll(selector){return selector==='button'?buttons:media}};
 const context={location:{hostname,pathname},document,window:{addEventListener(){},innerHeight:800,innerWidth:1200},
  crypto:{randomUUID},setInterval(fn){tick=fn},
  chrome:{runtime:{sendMessage(message){messages.push(message);return Promise.resolve()}}}};
 runInNewContext(source,context);
 return {messages,buttons,media,document,tick:()=>tick()};
}

test('Meet só sinaliza reunião após entrar na chamada',()=>{
 const page=load('meet.google.com','/abc-defg-hij');
 assert.equal(page.messages.length,0);
 page.buttons.push({getAttribute(name){return name==='aria-label'?'Sair da chamada':null}});
 page.tick();
 assert.equal(page.messages.at(-1).kind,'meeting');
 const session=page.messages.at(-1).sessionId;
 page.tick();
 assert.equal(page.messages.at(-1).sessionId,session);
 page.buttons.pop();
 page.tick();
 assert.equal(page.messages.at(-1).kind,'');
});

test('vídeo pausado ou aba oculta não é atividade passiva',()=>{
 const page=load('www.youtube.com','/watch');
 page.media.push({paused:true,ended:false,readyState:4,currentTime:25,duration:120,
  getBoundingClientRect(){return {width:640,height:360,top:0,left:0,bottom:360,right:640}}});
 page.tick();
 assert.equal(page.messages.length,0);
 page.media[0].paused=false;
 page.tick();
 assert.equal(page.messages.at(-1).kind,'video');
 page.media[0].getBoundingClientRect=()=>({width:0,height:0,top:0,left:0,bottom:0,right:0});
 page.tick();
 assert.equal(page.messages.at(-1).kind,'');
 page.media[0].getBoundingClientRect=()=>({width:640,height:360,top:0,left:0,bottom:360,right:640});
 page.tick();
 assert.equal(page.messages.at(-1).kind,'video');
 page.document.visibilityState='hidden';
 page.tick();
 assert.equal(page.messages.at(-1).kind,'');
});
