/* Termômetro de produtividade: reparte o tempo do relógio por classe, usando os
   mesmos trechos. Especificação: docs/superpowers/specs/2026-11-25-*. */
import {instante,lerMultirange,subtrair,unir} from './activityTotal.ts';
import type {Cronometro,Faixa,PausaAgente,SegV1,SegV2} from './activityTotal.ts';

export type Classe='produtivo'|'neutro'|'improdutivo';
export type Origem='regra'|'projeto'|'sugestao'|null;
export type TrechoV1=SegV1&{context_key:string};
export type TrechoV2=SegV2&{context_key:string;projeto_id?:string|null;cliente_id?:string|null;review_projeto_id?:string|null;review_cliente_id?:string|null};
export type Tempo={contexto:string;projeto:boolean;ms:number};
export type Item={chave:string;segundos:number;segundosProjeto:number;classe:Classe|null;origem:Origem};
export type Resumo={total:number;produtivo:number;neutro:number;improdutivo:number;aClassificar:number;nota:number|null;itens:Item[]};

/* Contexto do cronômetro sem captura por baixo: a pessoa declarou o trabalho. */
const CRONOMETRO='cronometro';
export const KOMUNIC='site:app.komunic.net';
const KOMUNIC_LOGIN=`${KOMUNIC}:login`;
export const LIMITE_SEM_CLASSE=.3;

const APPS:Record<Classe,string[]>={
 produtivo:['code','cursor','windowsterminal','powershell','cmd','excel','winword','powerpnt','acrobat','acrord32','claude','chatgpt','herd','dockerdesktop','mmc','mstsc','nfis','ngem','nlea','njob','njobexe','nrob'],
 neutro:['explorer','olk','outlook','notepad','snippingtool','taskmgr','anydesk','photos','credentialuibroker','rundll32','pcaui','werfault','7zg','unknown','whatsapp','whatsapp.root'],
 improdutivo:['spotify','steam','wmplayer'],
};
const SITES:Record<Classe,string[]>={
 produtivo:['gov.br','empresa.exemplo.com.br','empresa.local','questor.com.br','acessorias.com','komunic.net','github.com','supabase.com','claude.ai','claude.com','chatgpt.com','openai.com','business.facebook.com','docs.google.com','cloudflare.com','lovable.dev','lovable.app','canva.com'],
 neutro:['mail.google.com','outlook.com','outlook.office.com','outlook.live.com','mail.hostinger.com','google.com','bing.com','microsoftonline.com','whatsapp.com'],
 improdutivo:['facebook.com','instagram.com','tiktok.com','x.com','twitter.com','netflix.com','primevideo.com','disneyplus.com','globoplay.globo.com','twitch.tv','shopee.com.br','mercadolivre.com.br','amazon.com.br','aliexpress.com','shein.com'],
};
const NOMES:Record<string,string>={code:'VS Code',cursor:'Cursor',windowsterminal:'Terminal',powershell:'PowerShell',cmd:'Prompt de comando',excel:'Excel',winword:'Word',powerpnt:'PowerPoint',
 acrobat:'Acrobat',claude:'Claude',chatgpt:'ChatGPT',explorer:'Pastas do Windows',olk:'Outlook',outlook:'Outlook',notepad:'Bloco de notas',snippingtool:'Captura de tela',taskmgr:'Gerenciador de tarefas',
 anydesk:'AnyDesk',msedge:'Edge (site não identificado)',chrome:'Chrome (site não identificado)',firefox:'Firefox (site não identificado)','whatsapp.root':'WhatsApp',whatsapp:'WhatsApp',mmc:'Console do Windows',mstsc:'Área de trabalho remota',unknown:'Programa não identificado'};

export function chaveBase(contexto:string){
 const [tipo,nome]=contexto.split(':');
 return nome===undefined?contexto:`${tipo}:${nome}`;
}
const programa=(chave:string)=>chave.slice(4).replace(/\.exe$/i,'').toLowerCase();
export function nomeDaChave(chave:string){
 if(chave.startsWith('app:'))return NOMES[programa(chave)]||programa(chave);
 return chave.replace(/^(site|project):/,'');
}
const ehIP=(h:string)=>/^\d{1,3}(\.\d{1,3}){3}$/.test(h);
const redeInterna=(h:string)=>h==='localhost'||(ehIP(h)&&/^(10\.|127\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)/.test(h));
/* "a.b.com" → a.b.com, b.com, com: do mais específico para o mais geral. */
function cadeia(host:string){
 if(ehIP(host))return [host];
 const p=host.split('.');
 return p.map((_,i)=>p.slice(i).join('.'));
}
const CLASSES:Classe[]=['produtivo','neutro','improdutivo'];

export function sugestao(chave:string):Classe|null{
 if(chave.startsWith('project:'))return 'produtivo';
 if(chave.startsWith('app:')){const n=programa(chave);return CLASSES.find(c=>APPS[c].includes(n))??null}
 if(!chave.startsWith('site:'))return null;
 const host=chave.slice(5).toLowerCase();
 if(redeInterna(host))return 'produtivo';
 for(const h of cadeia(host)){const c=CLASSES.find(x=>SITES[x].includes(h));if(c)return c}
 return null;
}
function regraDe(chave:string,regras:Map<string,Classe>):Classe|undefined{
 if(!chave.startsWith('site:'))return regras.get(chave);
 for(const h of cadeia(chave.slice(5))){const r=regras.get(`site:${h}`);if(r)return r}
 return undefined;
}
export function decidir(contexto:string,regras:Map<string,Classe>,projeto:boolean):{classe:Classe|null;origem:Origem}{
 const chave=chaveBase(contexto),regra=regraDe(chave,regras);
 if(regra)return {classe:regra,origem:'regra'};
 if(contexto===KOMUNIC_LOGIN)return {classe:'neutro',origem:'sugestao'};
 if(projeto)return {classe:'produtivo',origem:'projeto'};
 const s=sugestao(chave);
 return s?{classe:s,origem:'sugestao'}:{classe:null,origem:null};
}

type Marcada={a:number;b:number;contexto:string;projeto:boolean};
/* V1 guarda segundos por contexto em cada minuto; se passam de 60, reparte. */
function marcadasV1(v1:TrechoV1[]):Marcada[]{
 const porMinuto=new Map<number,TrechoV1[]>();
 for(const s of v1){const m=instante(s.raw_start_at),l=porMinuto.get(m);if(l)l.push(s);else porMinuto.set(m,[s])}
 const out:Marcada[]=[];
 for(const [m,l] of porMinuto){
  const soma=l.reduce((t,s)=>t+Number(s.accounted_seconds),0),fator=soma>60?60/soma:1;
  let a=m;
  for(const s of l){const b=a+Number(s.accounted_seconds)*fator*1000;out.push({a,b,contexto:s.context_key,projeto:false});a=b}
 }
 return out;
}
export function tempoPorContexto(e:{inicio:number;fim:number;agora:number;v2:TrechoV2[];v1:TrechoV1[];cronometros:Cronometro[];pausas:PausaAgente[]}):Tempo[]{
 const marcadas=e.v2.length
  ?e.v2.flatMap(s=>(s.raw_active_intervals!=null?lerMultirange(s.raw_active_intervals):[[instante(s.raw_start_at),instante(s.raw_end_at)] as Faixa])
   .map(([a,b]):Marcada=>({a,b,contexto:s.context_key,projeto:Boolean(s.review_projeto_id||s.projeto_id||s.review_cliente_id||s.cliente_id)})))
  :marcadasV1(e.v1);
 const pausas=unir(e.pausas.map((p):Faixa=>[instante(p.started_at),p.ended_at?instante(p.ended_at):e.agora]));
 const limite=Math.min(e.fim,e.agora);
 const uteis=marcadas.flatMap(m=>(pausas.some(([x,y])=>x<m.b&&y>m.a)?subtrair([[m.a,m.b]],pausas):[[m.a,m.b] as Faixa])
  .map(([a,b]):Marcada=>({...m,a:Math.max(a,e.inicio),b:Math.min(b,limite)}))).filter(m=>m.b>m.a).sort((x,y)=>x.a-y.a);
 const soma=new Map<string,Tempo>();
 const somar=(contexto:string,projeto:boolean,v:number)=>{
  if(v<=0)return;
  const k=`${projeto?1:0}|${contexto}`,t=soma.get(k);
  if(t)t.ms+=v;else soma.set(k,{contexto,projeto,ms:v});
 };
 /* Em ordem de início: cada instante fica com o primeiro trecho que o cobre. */
 let cursor=-Infinity;
 for(const m of uteis){somar(m.contexto,m.projeto,m.b-Math.max(m.a,cursor));cursor=Math.max(cursor,m.b)}
 const cron=e.cronometros.filter(c=>c.hora_inicio&&(c.hora_fim||c.status==='em_andamento'))
  .map((c):Faixa=>[Math.max(instante(c.hora_inicio!),e.inicio),Math.min(c.hora_fim?instante(c.hora_fim):e.agora,limite)]).filter(([a,b])=>b>a);
 if(cron.length)for(const [a,b] of subtrair(cron,unir(uteis.map((m):Faixa=>[m.a,m.b]))))somar(CRONOMETRO,true,b-a);
 return [...soma.values()];
}

/* O atendimento é só pelo Komunic, mas a tela de login não é atendimento: vira
   contexto à parte, sem criar nem perder tempo. */
export function separarLoginKomunic(tempos:Tempo[],loginSegundos:number):Tempo[]{
 let resta=Math.max(0,loginSegundos)*1000;
 if(!resta)return tempos;
 return tempos.flatMap((t):Tempo[]=>{
  const login=t.contexto===KOMUNIC?Math.min(resta,t.ms):0;
  if(!login)return [t];
  resta-=login;
  return [...(t.ms>login?[{...t,ms:t.ms-login}]:[]),{contexto:KOMUNIC_LOGIN,projeto:false,ms:login}];
 });
}

export function resumir(tempos:Tempo[],regras:Map<string,Classe>,comProjeto:Set<string>):Resumo{
 const por={produtivo:0,neutro:0,improdutivo:0,aClassificar:0};
 const itens=new Map<string,Item>();
 for(const t of tempos){
  if(t.contexto===CRONOMETRO){por.produtivo+=t.ms;continue}
  const projeto=t.projeto||comProjeto.has(t.contexto),d=decidir(t.contexto,regras,projeto),chave=chaveBase(t.contexto);
  por[d.classe??'aClassificar']+=t.ms;
  let i=itens.get(chave);
  if(!i){const p=decidir(chave,regras,false);i={chave,segundos:0,segundosProjeto:0,classe:p.classe,origem:p.origem};itens.set(chave,i)}
  i.segundos+=t.ms;
  if(d.origem==='projeto')i.segundosProjeto+=t.ms;
 }
 const total=por.produtivo+por.neutro+por.improdutivo+por.aClassificar,classificado=total-por.aClassificar;
 const s=(v:number)=>Math.round(v/1000);
 return {
  total:s(total),produtivo:s(por.produtivo),neutro:s(por.neutro),improdutivo:s(por.improdutivo),aClassificar:s(por.aClassificar),
  nota:classificado>0&&por.aClassificar<=total*LIMITE_SEM_CLASSE+.5?Math.round(por.produtivo/classificado*100):null,
  itens:[...itens.values()].map(i=>({...i,segundos:s(i.segundos),segundosProjeto:s(i.segundosProjeto)})).sort((a,b)=>b.segundos-a.segundos),
 };
}
