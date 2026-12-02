export type CaptureSegment={context_key:string;raw_start_at:string;raw_end_at:string;accounted_seconds:number};
export type EvidenceBlock={context_key:string;start_at:string;end_at:string;accounted_seconds:number;last_seen_at:string};
export type RealInterval={start_at:string;end_at:string};

/* Um cartão por contexto no dia (não um por trecho contínuo): soma todo o
   tempo contabilizado daquele app/site, não importa quantas vezes a pessoa
   saiu e voltou. A ordem dos cartões segue a primeira vez que cada contexto
   apareceu — é essa ordem que o encaixe sequencial (packSequentially) usa
   depois pra decidir quem vem antes de quem. last_seen_at (a última vez de
   verdade que o contexto apareceu) é o que permite ao encaixe reconhecer uma
   pausa real entre um cartão e o próximo.

   Exceção: se uma pausa real (idleGaps) cai bem entre duas aparições do
   MESMO contexto, ele vira DOIS cartões, não um só. Sem isso, um app com uso
   de manhã e de novo à tarde (ex.: VS Code no mesmo projeto antes e depois do
   almoço) vira um cartão único cuja duração soma as duas pontas -- e como
   packSequentially encaixa esse cartão de um fôlego só a partir da primeira
   aparição, a pausa de verdade fica "escondida" dentro do próprio cartão em
   vez de aparecer no encaixe (bug real: PDF_SPLITTER - Visual Studio Code
   usado às 10:02 e de novo às 12:52, com o almoço de 11:42-12:52 no meio,
   virava um cartão só de 11:09-12:34 que atravessa o horário do almoço).
   idleGaps é opcional (default: nenhuma pausa conhecida) -- sem ele, o
   comportamento é o de sempre, um cartão por contexto. */
export function aggregateByContext(segments:CaptureSegment[], idleGaps:RealInterval[]=[]):EvidenceBlock[]{
 const byContext=new Map<string,CaptureSegment[]>();
 for(const seg of segments){
  const list=byContext.get(seg.context_key);
  if(list)list.push(seg);else byContext.set(seg.context_key,[seg]);
 }
 const blocks:EvidenceBlock[]=[];
 for(const [context_key,segs] of byContext.entries()){
  const sorted=[...segs].sort((a,b)=>a.raw_start_at<b.raw_start_at?-1:a.raw_start_at>b.raw_start_at?1:0);
  let acc=0,first=sorted[0].raw_start_at,last=sorted[0].raw_end_at;
  sorted.forEach((seg,i)=>{
   if(i>0&&idleGaps.some(g=>g.start_at>=last&&g.end_at<=seg.raw_start_at)){
    blocks.push({context_key,start_at:first,end_at:first,accounted_seconds:acc,last_seen_at:last});
    acc=0;first=seg.raw_start_at;
   }
   acc+=Number(seg.accounted_seconds)||0;
   if(seg.raw_end_at>last)last=seg.raw_end_at;
  });
  blocks.push({context_key,start_at:first,end_at:first,accounted_seconds:acc,last_seen_at:last});
 }
 return blocks.sort((a,b)=>a.start_at<b.start_at?-1:a.start_at>b.start_at?1:0);
}

/* Uma pausa de verdade (ex.: almoço) é um intervalo em que NENHUM contexto
   teve qualquer segmento — nem esse, nem outro. Junta as janelas reais de
   todos os segmentos (de todos os contextos) numa única linha do tempo e
   devolve os buracos que sobraram: só esses contam como pausa real. Trocar
   de app não gera pausa aqui, porque sempre tem algum segmento cobrindo
   aquele instante. Buracos menores que MIN_IDLE_SECONDS (10min) são
   descartados: uma pausa de 1-2min entre fechar uma coisa e abrir outra é
   ritmo normal de trabalho, não uma pausa — só vira buraco se durar de
   verdade. */
const MIN_IDLE_SECONDS=600;
export function globalIdleGaps(segments:{raw_start_at:string;raw_end_at:string}[]):RealInterval[]{
 if(segments.length===0)return [];
 const sorted=[...segments].sort((a,b)=>a.raw_start_at<b.raw_start_at?-1:a.raw_start_at>b.raw_start_at?1:0);
 const merged:RealInterval[]=[];
 for(const seg of sorted){
  const last=merged[merged.length-1];
  if(last&&seg.raw_start_at<=last.end_at){
   if(seg.raw_end_at>last.end_at)last.end_at=seg.raw_end_at;
  }else{
   merged.push({start_at:seg.raw_start_at,end_at:seg.raw_end_at});
  }
 }
 const gaps:RealInterval[]=[];
 for(let i=1;i<merged.length;i++){
  const start_at=merged[i-1].end_at,end_at=merged[i].start_at;
  if((new Date(end_at).getTime()-new Date(start_at).getTime())/1000>=MIN_IDLE_SECONDS)gaps.push({start_at,end_at});
 }
 return gaps;
}

/* Reencaixa os cartões um atrás do outro: o primeiro mantém o horário real
   de início; cada um depois começa onde o anterior terminou e dura o
   próprio tempo contabilizado. O horário real (com os intervalos em outros
   apps no meio) não aparece mais — só a ordem de chegada de cada contexto
   importa. Exceção: se idleGaps aponta uma pausa de verdade (ninguém usando
   nada), ela entra no relógio em vez de ser fechada — ex.: almoço variável,
   sem horário fixo, continua aparecendo do jeito que realmente aconteceu.

   Cada pausa é "consumida" comparando o fim dela com o início de verdade
   (first_seen) de CADA cartão, nunca com o last_seen_at do cartão anterior:
   um contexto revisitado depois da pausa (ex.: Edge usado de manhã e de
   novo à tarde) guarda em last_seen_at a última aparição do DIA INTEIRO, já
   depois da pausa — comparar com ele faria a pausa nunca ser vista. Como os
   cartões já vêm ordenados por primeira aparição e as pausas por quando
   aconteceram, basta avançar um ponteiro: toda pausa que termina antes do
   início de um cartão já passou e entra no relógio exatamente ali, não
   importa de quem for esse cartão nem o que ele faz depois.

   Pedido explícito do usuário: esse horário encaixado deve virar o horário
   oficial salvo no registro (ao menos na V1 — a V2 recalcula o horário
   oficial a partir da evidência real no banco, então lá isso é só exibido,
   não é o que fica salvo). */
export function packSequentially(blocks:EvidenceBlock[],idleGaps:RealInterval[]=[]):EvidenceBlock[]{
 if(blocks.length===0)return [];
 const gaps=[...idleGaps].sort((a,b)=>a.start_at<b.start_at?-1:a.start_at>b.start_at?1:0);
 let clock=new Date(blocks[0].start_at).getTime(),gapIdx=0;
 return blocks.map(b=>{
  const blockStart=new Date(b.start_at).getTime();
  while(gapIdx<gaps.length&&new Date(gaps[gapIdx].end_at).getTime()<=blockStart){
   clock+=new Date(gaps[gapIdx].end_at).getTime()-new Date(gaps[gapIdx].start_at).getTime();
   gapIdx++;
  }
  const start_at=new Date(clock).toISOString();
  clock+=b.accounted_seconds*1000;
  const end_at=new Date(clock).toISOString();
  return {...b,start_at,end_at};
 });
}

export type CapturedEntry={id:string;data:string;hora_inicio:string|null;horas_gastas:number|null;capture_bucket_id:string|null;timer_session_id:string|null};
// Pack the complete day's captured records before applying presentation filters.
// Manual entries and real timers keep their actual times.
export function packCapturedEntries(entries:CapturedEntry[],idleGapsByDay:Map<string,RealInterval[]> = new Map()):Map<string,EvidenceBlock>{
 const days=new Map<string,EvidenceBlock[]>();
 for(const entry of entries){
  if(!entry.capture_bucket_id||entry.timer_session_id||!entry.hora_inicio||entry.horas_gastas==null)continue;
  const blocks=days.get(entry.data)||[];
  const accounted_seconds=Number(entry.horas_gastas)*3600;
  const last_seen_at=new Date(new Date(entry.hora_inicio).getTime()+accounted_seconds*1000).toISOString();
  blocks.push({context_key:entry.id,start_at:entry.hora_inicio,end_at:entry.hora_inicio,accounted_seconds,last_seen_at});
  days.set(entry.data,blocks);
 }
 const result=new Map<string,EvidenceBlock>();
 for(const [day,blocks] of days.entries()){
  blocks.sort((a,b)=>Date.parse(a.start_at)-Date.parse(b.start_at)||a.context_key.localeCompare(b.context_key));
  for(const block of packSequentially(blocks,idleGapsByDay.get(day)||[]))result.set(block.context_key,block);
 }
 return result;
}
