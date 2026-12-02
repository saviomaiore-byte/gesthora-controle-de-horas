/* Tempo total em atividade do dia: união dos trechos reais, sem olhar se já foi
   registrado ou falta revisar. activity_daily.detected_seconds não serve: é
   reduzido por cronômetro e divisão, e dia V2 não passa por ele.
   Captura fora das pausas do agente + cronômetros; sobreposição conta uma vez. */
export type Faixa=[number,number];
export type SegV2={raw_start_at:string;raw_end_at:string;raw_active_intervals?:string|null};
export type SegV1={raw_start_at:string;accounted_seconds:number};
export type Cronometro={hora_inicio:string|null;hora_fim:string|null;status:string};
export type PausaAgente={started_at:string;ended_at:string|null};

/* "2026-10-22 12:00:00.5+00" (texto do Postgres) e ISO. */
export function instante(t:string){
 return Date.parse(t.trim().replace(' ','T').replace(/([+-]\d\d)$/,'$1:00'));
}
export function lerMultirange(texto:string):Faixa[]{
 return [...texto.matchAll(/[[(]"?([^",\])]+)"?,"?([^",\])]+)"?[\])]/g)]
  .map(m=>[instante(m[1]),instante(m[2])] as Faixa).filter(([a,b])=>b>a);
}
export function unir(faixas:Faixa[]):Faixa[]{
 const out:Faixa[]=[];
 for(const [a,b] of [...faixas].filter(([x,y])=>y>x).sort((x,y)=>x[0]-y[0])){
  const u=out[out.length-1];
  if(u&&a<=u[1])u[1]=Math.max(u[1],b);else out.push([a,b]);
 }
 return out;
}
export function subtrair(faixas:Faixa[],fora:Faixa[]):Faixa[]{
 let resto=unir(faixas);
 for(const [a,b] of unir(fora)){
  resto=resto.flatMap(([x,y]):Faixa[]=>b<=x||a>=y?[[x,y]]:[[x,Math.min(a,y)],[Math.max(b,x),y]]).filter(([x,y])=>y>x);
 }
 return resto;
}
/* V1 guarda segundos ativos por contexto em cada minuto: os contextos do mesmo
   minuto vêm um após o outro, até 60 s. */
function minutosV1(v1:SegV1[]):Faixa[]{
 const porMinuto=new Map<number,number>();
 for(const s of v1){const m=instante(s.raw_start_at);porMinuto.set(m,Math.min(60,(porMinuto.get(m)||0)+Number(s.accounted_seconds)))}
 return [...porMinuto].map(([m,s]):Faixa=>[m,m+s*1000]);
}
export function faixasEmAtividade(e:{inicio:number;fim:number;agora:number;v2:SegV2[];v1:SegV1[];cronometros:Cronometro[];pausas:PausaAgente[]}):Faixa[]{
 const captura=e.v2.length
  ?e.v2.flatMap((s):Faixa[]=>s.raw_active_intervals!=null?lerMultirange(s.raw_active_intervals):[[instante(s.raw_start_at),instante(s.raw_end_at)]])
  :minutosV1(e.v1);
 const pausas=e.pausas.map((p):Faixa=>[instante(p.started_at),p.ended_at?instante(p.ended_at):e.agora]);
 const cron=e.cronometros.filter(c=>c.hora_inicio&&(c.hora_fim||c.status==='em_andamento'))
  .map((c):Faixa=>[instante(c.hora_inicio!),c.hora_fim?instante(c.hora_fim):e.agora]);
 return unir([...subtrair(captura,pausas),...cron])
  .map(([a,b]):Faixa=>[Math.max(a,e.inicio),Math.min(b,e.fim,e.agora)]).filter(([a,b])=>b>a);
}
export const segundosDe=(f:Faixa[])=>Math.round(f.reduce((t,[a,b])=>t+(b-a),0)/1000);
