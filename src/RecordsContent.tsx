import {useCallback,useEffect,useMemo,useRef,useState} from 'react';
import type {FormEvent,ReactNode} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {Link} from 'react-router-dom';
import {notifyTimerChanged,onTimerChanged} from './timerBus';
import {PageHead,useConfirm} from './DashboardLayout';
import {AppIcon,OrigemPicker,chaveSimples,useOrigens} from './appIcons';
import {textoOrigem} from './descriptionDrafts';
import {csvCell} from './csvCell';
import {PendingReviewDialog,PendingReviewDialogV2,type Activity,type V2Pending} from './ReviewSuggestions';
import {PassiveReview} from './PassiveReview';
import {SplitActivityDialog} from './SplitActivityDialog';
import {aggregateByContext,packSequentially,packCapturedEntries,globalIdleGaps,type EvidenceBlock,type RealInterval} from './v2EvidenceBlocks';

type Entry={
 id:string;data:string;descricao:string|null;detalhe:string|null;horas_gastas:number|null;
 tipo:string|null;modo:string;status:string;approval_status:string;
 hora_inicio:string|null;hora_fim:string|null;
 projeto_id:string|null;cliente_id:string|null;empresa_id:string|null;
 timer_session_id:string|null;capture_bucket_id:string|null;
 projetos:{nome:string}|null;clientes:{nome:string}|null;empresas:{nome:string}|null;
};
type Projeto={id:string;nome:string;cliente_id:string|null;status:string|null};
type Cliente={id:string;nome:string};
type Preset='todos'|'hoje'|'semana'|'mes'|'personalizado';
/* Modo projeto: a mesma tela, filtrada por um projeto e com os cards dele. */
export type ProjetoEscopo={id:string;nome:string;dataInicio:string|null;dataFim:string|null;concluido:boolean};
/* Pasta de cliente dentro do projeto: mesma tela, filtrada também pelo cliente. */
export type ClienteEscopo={id:string;nome:string};

const SELECT='id,data,descricao,detalhe,horas_gastas,tipo,modo,status,approval_status,hora_inicio,hora_fim,projeto_id,cliente_id,empresa_id,timer_session_id,capture_bucket_id,projetos(nome),clientes(nome),empresas(nome)';

const iso=(d:Date)=>[d.getFullYear(),String(d.getMonth()+1).padStart(2,'0'),String(d.getDate()).padStart(2,'0')].join('-');
const monthStart=()=>{const d=new Date();d.setDate(1);return iso(d)};
/* Semana começa na segunda, como no calendário de trabalho. */
const weekStart=()=>{const d=new Date();d.setDate(d.getDate()-((d.getDay()+6)%7));return iso(d)};
const shortDate=(d:string)=>{const [y,m,day]=d.split('-');return `${day}/${m}/${y.slice(2)}`};
const longDate=(d:string)=>{const [y,m,day]=d.split('-');return `${day}/${m}/${y}`};
const hhmm=(t:string)=>new Date(t).toLocaleTimeString('pt-BR',{hour:'2-digit',minute:'2-digit'});
const clock=(s:number)=>[Math.floor(s/3600),Math.floor(s/60)%60,Math.floor(s)%60]
 .map(n=>String(n).padStart(2,'0')).join(':');
/* Com segundos: em HH:MM uma sessão de 20s aparecia como 00:00. */
const hours=(h:number|null)=>clock(Math.round((h??0)*3600));
const hoursHM=(h:number)=>{const m=Math.round(h*60);return `${Math.floor(m/60)}:${String(m%60).padStart(2,'0')}`};
const elapsed=(since:string,now:number)=>clock(Math.max(0,Math.floor((now-new Date(since).getTime())/1000)));

/* Referência da barra de progresso: 8h por dia útil do período. Não há meta
   cadastrada no banco, então o rótulo deixa a conta explícita. */
const HORAS_DIA_UTIL=8;
function diasUteis(from:string,to:string){
 let n=0;const d=new Date(`${from}T12:00`),fim=new Date(`${to}T12:00`);
 while(d<=fim){const w=d.getDay();if(w!==0&&w!==6)n++;d.setDate(d.getDate()+1)}
 return n;
}

const WEEKDAY=['Domingo','Segunda','Terça','Quarta','Quinta','Sexta','Sábado'];
function dayLabel(d:string){
 const hoje=new Date(),ontem=new Date();ontem.setDate(hoje.getDate()-1);
 if(d===iso(hoje))return 'Hoje';
 if(d===iso(ontem))return 'Ontem';
 return WEEKDAY[new Date(`${d}T12:00`).getDay()];
}

/* Rascunho/rejeitado: mesma condição da policy entries_delete e do trigger
   checar_acesso_apontamento, que bloqueia editar 'enviado' e 'aprovado'. */
const editavel=(e:Entry)=>e.approval_status==='rascunho'||e.approval_status==='rejeitado';
/* Registro da coleta: o trigger só aceita mexer em janela e classificação. */
const soClassifica=(e:Entry)=>e.approval_status==='aprovado';
const hourInput=(t:string)=>{
 const d=new Date(t);
 return `${String(d.getHours()).padStart(2,'0')}:${String(d.getMinutes()).padStart(2,'0')}`;
};
const contexto=(e:Entry)=>
 [e.projetos?.nome,e.clientes?.nome].filter(Boolean).join(' · ')||(e.tipo==='interno'?'Interno':'—');
const projetoDe=(e:Entry)=>e.projetos?.nome||(e.tipo==='interno'?'Interno':'—');
const origemTipo=(e:Entry)=>e.timer_session_id||e.modo==='ponto'?'Cronômetro':e.capture_bucket_id||soClassifica(e)?'Coleta automática':'Manual';
const origem=textoOrigem;

const APPROVAL:Record<string,{label:string;cls:string}>={
 rascunho:{label:'Rascunho',cls:'draft'},
 enviado:{label:'Enviado',cls:'sent'},
 aprovado:{label:'Registrado',cls:'ok'},
 rejeitado:{label:'Rejeitado',cls:'bad'},
};

/* Cor estável por nome: o mesmo contexto ou aplicativo mantém a cor entre
   recargas sem precisar de cadastro. Só tokens do tema, para valer no claro. */
const PALETTE=['var(--hc-accent-bright)','var(--hc-ok-soft)','var(--hc-warn)','var(--hc-danger-soft)','var(--hc-code-yellow)','var(--hc-accent-pale)'];
const colorOf=(s:string)=>{let h=0;for(const c of s)h=(h*31+c.charCodeAt(0))|0;return PALETTE[Math.abs(h)%PALETTE.length]};

/* Registro da captura automática não é apagado: o tempo volta para a fila de
   revisão (devolver_registro_para_revisao). Sessão de cronômetro não entra —
   a RPC recusa, porque aquele tempo não veio da fila. */
const voltaParaRevisao=(e:Entry,splitIds:Set<string>)=>!e.timer_session_id&&(!!e.capture_bucket_id||splitIds.has(e.id));
const podeExcluir=(e:Entry,splitIds:Set<string>)=>voltaParaRevisao(e,splitIds)
 ||(!e.capture_bucket_id&&(!!e.timer_session_id||editavel(e)||soClassifica(e)));
const diasEntre=(a:string,b:string)=>Math.round((new Date(`${b}T12:00`).getTime()-new Date(`${a}T12:00`).getTime())/86400000);

/* O banco recusa sobreposição com tempo já contabilizado, para o mesmo período
   não ser contado pela coleta e pelo cronômetro. A mensagem original fala em
   "iniciar", o que confunde quem está editando. */
function explicarErro(mensagem:string){
 if(mensagem.includes("já confirmado pela captura")||mensagem.includes("já confirmado por sugestão")){
  return "Esse horário se sobrepõe a tempo que a coleta automática já registrou. "
   +"Escolha um intervalo livre, ou ajuste primeiro o registro da coleta que ocupa esse período — "
   +"senão o mesmo tempo entraria em dobro.";
 }
 if(mensagem.includes("intervalos da sessão são imutáveis")){
  return "Não foi possível ajustar a sessão deste cronômetro. Recarregue a página e tente de novo.";
 }
 return mensagem;
}


export function RecordsContent({db,userId,projeto,cliente,topo,meio,dayOnly,externalOpen,onExternalOpenChange,onDayChanged}: {
 db:SupabaseClient;userId:string;dayOnly?:string;externalOpen?:boolean;onExternalOpenChange?:(open:boolean)=>void;onDayChanged?:()=>void;
 /* Só com projeto: lista, totais e cronômetro ficam nesta pasta de cliente. */
 cliente?:ClienteEscopo;
 /* Com projeto: lista só dele, cronômetro inicia nele e os cards falam dele. */
 projeto?:ProjetoEscopo;
 /* Substitui o cabeçalho da página (no projeto, a capa e o vínculo automático). */
 topo?:ReactNode;
 /* Entre os cards e a lista (no projeto, as pastas de clientes). */
 meio?:ReactNode;
}){
 const [from,setFrom]=useState(dayOnly||monthStart());
 const [to,setTo]=useState(dayOnly||iso(new Date()));
 const [preset,setPreset]=useState<Preset>(dayOnly?'personalizado':projeto?'todos':'mes');
 /* 'Todos os dias' não filtra data: o projeto mostra o histórico inteiro. */
 const semData=preset==='todos';
 const [totalProjeto,setTotalProjeto]=useState(0);
 const [pararModoProjeto,setPararModoProjeto]=useState(false);
 const [rows,setRows]=useState<Entry[]>([]);
 const [running,setRunning]=useState<Entry|null>(null);
 const [loading,setLoading]=useState(true);
 const [error,setError]=useState('');
 const [busyId,setBusyId]=useState('');
 const [timerErr,setTimerErr]=useState('');
 const [timerTask,setTimerTask]=useState('');
 const [now,setNow]=useState(Date.now());
 const fromRef=useRef<HTMLInputElement>(null);

 /* Filtros locais sobre o período carregado. */
 const [busca,setBusca]=useState('');
 const [filtroEmpresa,setFiltroEmpresa]=useState('');
 const [filtroCtx,setFiltroCtx]=useState<string|null>(null);
 const [soRascunho,setSoRascunho]=useState(false);

 const [projetos,setProjetos]=useState<Projeto[]>([]);
 const [clientes,setClientes]=useState<Cliente[]>([]);
 const [empresas,setEmpresas]=useState<Cliente[]>([]);
 const [editing,setEditing]=useState<Entry|null>(null);
 const [pendentes,setPendentes]=useState<Activity[]>([]);
 const [splitIds,setSplitIds]=useState<Set<string>>(new Set());
 // Um mapa por dia: o encaixe sequencial (packSequentially) reinicia a cada
 // dia — "primeiro contexto visto" só faz sentido dentro do mesmo dia.
 const [v1BlocksByDay,setV1BlocksByDay]=useState<Map<string,EvidenceBlock[]>>(new Map());
 // Mesma ideia pra captura V2 (activity_capture_segments em vez de
 // activity_minute_segments) — é o que dá o horário real ao "captura V2"
 // que antes aparecia sem período, igual ao horário encaixado de Relatórios.
 const [v2BlocksByDay,setV2BlocksByDay]=useState<Map<string,EvidenceBlock[]>>(new Map());
 // Pausas de verdade (ninguém usando nada) por dia — usadas tanto pra
 // encaixar pendentes quanto pra encaixar registros já confirmados entre si.
 const [idleGapsByDay,setIdleGapsByDay]=useState<Map<string,RealInterval[]>>(new Map());
 const [reviewing,setReviewing]=useState<Activity|null>(null);
 const [pendentesV2,setPendentesV2]=useState<V2Pending[]>([]);
 const [reviewingV2,setReviewingV2]=useState<V2Pending|null>(null);
 const [splitting,setSplitting]=useState<Activity|null>(null);
 const [splittingV2,setSplittingV2]=useState<V2Pending|null>(null);
 const [fEmpresa,setFEmpresa]=useState('');
 const [ajuste,setAjuste]=useState<{id:string;inicio:string}|null>(null);
 const [open,setOpen]=useState(externalOpen||false);
 useEffect(()=>{if(externalOpen!==undefined)setOpen(externalOpen)},[externalOpen]);
 const [saving,setSaving]=useState('');
 const [fErr,setFErr]=useState('');
 const [fData,setFData]=useState(dayOnly||iso(new Date()));
 const [fProjeto,setFProjeto]=useState('');
 const [fCliente,setFCliente]=useState('');
 const [fDesc,setFDesc]=useState('');
 const [fDetalhe,setFDetalhe]=useState('');
 const [fIni,setFIni]=useState('');
 const [fFim,setFFim]=useState('');
 const [fH,setFH]=useState('0');
 const [fM,setFM]=useState('30');
 /* Programa/site escolhido à mão ('app:<exe>'/'site:<host>'), só sem origem da coleta. */
 const [fOrigem,setFOrigem]=useState('');
 const [versaoOrigem,setVersaoOrigem]=useState(0);
 const [pararAberto,setPararAberto]=useState(false);
 const [pararEntryId,setPararEntryId]=useState('');
 const [pararTitulo,setPararTitulo]=useState('');
 const [pararDetalhe,setPararDetalhe]=useState('');
 const [pararDestinoType,setPararDestinoType]=useState<'projeto'|'cliente'|'empresa'|'nenhum'>('projeto');
 const [pararProjectId,setPararProjectId]=useState('');
 const [pararClienteId,setPararClienteId]=useState('');
 const [pararEmpresaId,setPararEmpresaId]=useState('');
 const [pararSalvando,setPararSalvando]=useState(false);
 const [pararErro,setPararErro]=useState('');
 const {confirm,dialog}=useConfirm();

 const toMin=(t:string)=>{const [h,m]=t.split(':').map(Number);return h*60+m};
 const fromMin=(m:number)=>`${String(Math.floor(m/60)).padStart(2,'0')}:${String(m%60).padStart(2,'0')}`;
 const spanMin=fIni&&fFim?toMin(fFim)-toMin(fIni):null;
 /* Em modo 'ponto' o trigger calcular_horas_apontamento recalcula a duração a
    partir do intervalo, então horas/minutos digitados seriam descartados. */
 const exigeHorario=editing?.modo==='ponto';
 /* Coleta do agente: desde a migração 20261015182229 o ramo 'aprovado' de
    checar_acesso_apontamento libera data, atividade, descrição e qualquer
    duração positiva. Só o caminho de escrita continua diferente. */
 const travado=!!editing&&soClassifica(editing);
 /* Coleta por bucket não tem activity_daily para espelhar: o texto é gravado
    direto, sem a RPC que renomeia a atividade capturada junto. */
 const semDaily=travado&&!!editing?.capture_bucket_id;
 /* Cronômetro de projeto: projeto e intervalo pertencem à sessão; o horário
    só muda por ajustar_horario_cronometro, que mantém sessão e registro juntos. */
 const sessao=!!editing?.timer_session_id;
 /* Fora da coleta, início e fim mandam na duração: horas/minutos digitados
    movem o fim, para não existirem duas fontes de verdade em conflito. Na
    coleta não: a janela guardada pode divergir do tempo contabilizado, e é o
    tempo que precisa aparecer em horas/minutos. */
 const porHorario=!travado&&spanMin!==null;
 const minOriginal=editing?Math.round(Number(editing.horas_gastas??0)*60):0;
 function mudarDuracao(h:string,m:string){
  if(porHorario){
   const fim=toMin(fIni)+Math.max(0,Number(h||0))*60+Math.max(0,Number(m||0));
   if(fim>=24*60){setFErr('A duração passa da meia-noite; ajuste o início.');return}
   setFErr('');setFFim(fromMin(fim));
  }else{setFH(h);setFM(m)}
 }

 const load=useCallback(async()=>{
  setLoading(true);
  /* O cronômetro em curso é buscado fora do filtro: iniciado em outro dia, ele
     sumiria da lista e ficaria impossível de parar. O banco garante no máximo um. */
  let q=db.from('apontamentos').select(SELECT).eq('profile_id',userId).eq('status','finalizado');
  if(dayOnly)q=q.eq('data',dayOnly);
  if(projeto)q=q.eq('projeto_id',projeto.id);
  if(projeto&&cliente)q=q.eq('cliente_id',cliente.id);
  if(!semData)q=q.gte('data',from).lte('data',to);
  // Pendente (ainda sem apontamento) só faz sentido na lista geral: dentro de
  // uma pasta de projeto/cliente não há como uma atividade sem destino
  // pertencer a ela. "Todos os dias" (semData) só existe no modo projeto.
  const mostraPendentes=!projeto;
  const pendDe=dayOnly||from,pendAte=dayOnly||to;
  const pendAteNextDate=new Date(`${pendAte}T12:00:00`);pendAteNextDate.setDate(pendAteNextDate.getDate()+1);
  const pendAteNext=iso(pendAteNextDate);
  const splitQuery=db.from('activity_capture_splits').select('child_entry_id').eq('profile_id',userId).not('child_entry_id','is',null);
  const [list,active,geral,dailyResult,allocResult,v2DaysResult,v2PendingResult,minuteResult,captureResult,splitResult]=await Promise.all([
   q.order('data',{ascending:false}).order('hora_inicio',{ascending:true}).limit(1000),
   db.from('apontamentos').select(SELECT).eq('profile_id',userId)
     .eq('status','em_andamento').maybeSingle(),
   /* Total do projeto é do histórico inteiro: não muda com o filtro. */
   projeto
    ?(cliente
      ?db.from('apontamentos').select('horas_gastas').eq('profile_id',userId)
        .eq('projeto_id',projeto.id).eq('cliente_id',cliente.id).eq('status','finalizado')
      :db.from('apontamentos').select('horas_gastas').eq('profile_id',userId)
        .eq('projeto_id',projeto.id).eq('status','finalizado'))
    :Promise.resolve({data:[] as {horas_gastas:number|null}[]}),
   mostraPendentes
    ?db.from('activity_daily').select('day,context_key,context_label,review_label,apontamento_id,projeto_id,app,project_hint,detected_seconds,confirmed_seconds,first_seen_at,last_seen_at').eq('profile_id',userId).gte('day',pendDe).lte('day',pendAte)
    :Promise.resolve({data:[] as Activity[]}),
   mostraPendentes
    ?db.from('activity_allocations').select('day,context_key').eq('profile_id',userId).gte('day',pendDe).lte('day',pendAte)
    :Promise.resolve({data:[] as {day:string;context_key:string}[]}),
   mostraPendentes
    ?db.from('project_activity_buckets').select('day').eq('profile_id',userId).gte('day',pendDe).lte('day',pendAte)
    :Promise.resolve({data:[] as {day:string}[]}),
   // Dia que já trocou pra captura V2 (cronômetro de tarefa ativo em algum
   // momento) tem a atividade pendente aqui também, não só na V1.
   mostraPendentes
    ?db.from('project_activity_buckets').select('id,day,context_key,review_label,accounted_seconds').eq('profile_id',userId).gte('day',pendDe).lte('day',pendAte).is('projeto_id',null).is('apontamento_id',null).gt('accounted_seconds',300)
    :Promise.resolve({data:[] as V2Pending[]}),
   // Horário encaixado (sem os furos de quando trocou de app): mesma lógica
   // da fila de revisão, um contexto por dia, reencaixado por dia. A tabela
   // não tem coluna "day" — filtra por instante e deriva o dia depois.
   mostraPendentes
    ?db.from('activity_minute_segments').select('context_key,raw_start_at,raw_end_at,accounted_seconds').eq('profile_id',userId)
       .gte('raw_start_at',new Date(`${pendDe}T00:00:00-03:00`).toISOString())
       .lt('raw_start_at',new Date(`${pendAteNext}T00:00:00-03:00`).toISOString())
       .limit(20000)
    :Promise.resolve({data:[] as {context_key:string;raw_start_at:string;raw_end_at:string;accounted_seconds:number}[]}),
   // Mesmo horário encaixado da Fila de Revisão (Relatórios), mas pra V2. Sem
   // filtro de confirmação: precisamos do dia inteiro (confirmado ou não) pra
   // achar as pausas de verdade (globalIdleGaps) — um trecho já confirmado
   // também prova que teve atividade, não é hora vaga.
   mostraPendentes
    ?db.from('activity_capture_segments').select('context_key,raw_start_at,raw_end_at,accounted_seconds,projeto_id,review_projeto_id,review_cliente_id,review_empresa_id').eq('profile_id',userId)
       .gte('raw_start_at',new Date(`${pendDe}T00:00:00-03:00`).toISOString())
       .lt('raw_start_at',new Date(`${pendAteNext}T00:00:00-03:00`).toISOString())
       .limit(20000)
    :Promise.resolve({data:[] as {context_key:string;raw_start_at:string;raw_end_at:string;accounted_seconds:number;projeto_id:string|null;review_projeto_id:string|null;review_cliente_id:string|null;review_empresa_id:string|null}[]}),
   semData?splitQuery:splitQuery.gte('day',pendDe).lte('day',pendAte),
  ]);
  setTotalProjeto(((geral.data||[]) as {horas_gastas:number|null}[]).reduce((s,r)=>s+Number(r.horas_gastas??0),0));
  setError(list.error?.message||splitResult.error?.message||'');
  setRows(list.error||splitResult.error?[]:(list.data||[]) as unknown as Entry[]);
  setSplitIds(new Set(((splitResult.data||[]) as {child_entry_id:string}[]).map(split=>split.child_entry_id)));
  setRunning((active.data||null) as unknown as Entry|null);
  const v2Days=new Set(((v2DaysResult.data||[]) as {day:string}[]).map(r=>r.day));
  const allocated=new Set(((allocResult.data||[]) as {day:string;context_key:string}[]).map(r=>`${r.day}/${r.context_key}`));
  const daily=(dailyResult.data||[]) as Activity[];
  // Mais de 5 minutos sem registro: aparece em Registros pra revisar, igual
  // combinado — só não entra quem já foi dividido, ou cujo dia já trocou
  // pra captura V2 (ela usa outra fila própria).
  setPendentes(daily.filter(row=>!v2Days.has(row.day)&&!allocated.has(`${row.day}/${row.context_key}`)
   &&!row.apontamento_id&&Number(row.detected_seconds)-Number(row.confirmed_seconds)>300));
  setPendentesV2((v2PendingResult.data||[]) as V2Pending[]);
  // America/Sao_Paulo é UTC-3 fixo (sem horário de verão desde 2019) — tirar
  // 3h do instante e ler a data em UTC dá o dia local, sem precisar de Intl.
  const diaLocal=(isoInstant:string)=>new Date(new Date(isoInstant).getTime()-3*3600*1000).toISOString().slice(0,10);
  const porDia=new Map<string,{context_key:string;raw_start_at:string;raw_end_at:string;accounted_seconds:number}[]>();
  for(const seg of (minuteResult.data||[]) as {context_key:string;raw_start_at:string;raw_end_at:string;accounted_seconds:number}[]){
   const dia=diaLocal(seg.raw_start_at);
   const lista=porDia.get(dia);if(lista)lista.push(seg);else porDia.set(dia,[seg]);
  }
  const idleGapsPorDia=new Map<string,ReturnType<typeof globalIdleGaps>>(
   [...porDia.entries()].map(([dia,segs])=>[dia,globalIdleGaps(segs)]));
  setV1BlocksByDay(new Map([...porDia.entries()].map(([dia,segs])=>{
   const gaps=idleGapsPorDia.get(dia)||[];
   return [dia,packSequentially(aggregateByContext(segs,gaps),gaps)];
  })));
  const porDiaV2All=new Map<string,{context_key:string;raw_start_at:string;raw_end_at:string;accounted_seconds:number;projeto_id:string|null;review_projeto_id:string|null;review_cliente_id:string|null;review_empresa_id:string|null}[]>();
  for(const seg of (captureResult.data||[]) as {context_key:string;raw_start_at:string;raw_end_at:string;accounted_seconds:number;projeto_id:string|null;review_projeto_id:string|null;review_cliente_id:string|null;review_empresa_id:string|null}[]){
   const dia=diaLocal(seg.raw_start_at);
   const lista=porDiaV2All.get(dia);if(lista)lista.push(seg);else porDiaV2All.set(dia,[seg]);
  }
  for(const [dia,segs] of porDiaV2All.entries())idleGapsPorDia.set(dia,globalIdleGaps(segs));
  setV2BlocksByDay(new Map([...porDiaV2All.entries()].map(([dia,segs])=>{
   const pendentesSegs=segs.filter(s=>!s.projeto_id&&!s.review_projeto_id&&!s.review_cliente_id&&!s.review_empresa_id);
   const gaps=idleGapsPorDia.get(dia)||[];
   return [dia,packSequentially(aggregateByContext(pendentesSegs,gaps),gaps)];
  })));
  setIdleGapsByDay(idleGapsPorDia);
  setLoading(false);
 },[db,userId,from,to,semData,projeto?.id,cliente?.id,dayOnly]);

 useEffect(()=>{void load()},[load]);

 /* Parar pelo indicador global precisa refletir aqui na hora. */
 useEffect(()=>onTimerChanged(()=>void load()),[load]);

 const loadRefs=useCallback(async()=>{
  const [p,c,e]=await Promise.all([
   db.from('projetos').select('id,nome,cliente_id,status').order('nome'),
   db.from('clientes').select('id,nome').order('nome'),
   db.from('empresas').select('id,nome').eq('ativo',true).order('nome'),
  ]);
  setProjetos((p.data||[]) as Projeto[]);
  setClientes((c.data||[]) as Cliente[]);
  setEmpresas((e.data||[]) as Cliente[]);
 },[db]);

 useEffect(()=>{void loadRefs()},[loadRefs]);

 useEffect(()=>{
  if(!running)return;
  const t=setInterval(()=>setNow(Date.now()),1000);
  return()=>clearInterval(t);
 },[running]);

 /* Esc fecha o painel lateral, como os demais diálogos. */
 useEffect(()=>{
  if(!open)return;
  const onKey=(ev:KeyboardEvent)=>{if(ev.key==='Escape')resetForm()};
  window.addEventListener('keydown',onKey);
  return()=>window.removeEventListener('keydown',onKey);
 },[open]);

 function aplicarPreset(p:Preset){
  setPreset(p);
  const hoje=iso(new Date());
  if(p==='todos'){setTo(hoje)}
  else if(p==='hoje'){setFrom(hoje);setTo(hoje)}
  else if(p==='semana'){setFrom(weekStart());setTo(hoje)}
  else if(p==='mes'){setFrom(monthStart());setTo(hoje)}
  else fromRef.current?.focus();
 }

 function validate(desc:string){
  /* chk_projeto_ou_cliente: precisa de projeto OU cliente OU (interno + descrição). */
  if(!fProjeto&&!fCliente&&!desc){setFErr('Sem projeto e sem cliente, a descrição é obrigatória.');return false}
  return true;
 }

 function base(desc:string){
  return {
   profile_id:userId,
   descricao:desc||null,
   detalhe:fDetalhe.trim()||null,
   projeto_id:fProjeto||null,
   /* Com projeto, o trigger infere o cliente; mandar o nosso daria
      "Cliente não corresponde ao projeto" se divergisse. */
   cliente_id:clienteFixo?null:(fCliente||null),
   empresa_id:fEmpresa||null,
   tipo:fProjeto||fCliente?'projeto':'interno',
   approval_status:'rascunho',
  };
 }

 /* Projeto com cliente único (campo legado) define o cliente; projeto com
    vários clientes (projeto_clientes) deixa escolher qual deles. */
 const clienteFixo=fProjeto?projetos.find(p=>p.id===fProjeto)?.cliente_id||'':'';

 function resetForm(){
  setFDesc('');setFDetalhe('');setFH('0');setFM('30');setFIni('');setFFim('');setFCliente(cliente?.id||'');
  setFProjeto(projeto?.id||'');setFEmpresa('');setFData(dayOnly||iso(new Date()));setEditing(null);setFOrigem('');
  setOpen(false);onExternalOpenChange?.(false);setFErr('');
 }

 function novo(){resetForm();setOpen(true);onExternalOpenChange?.(true)}

 /* A origem manual fica em apontamento_origens, fora das regras de edição do
    registro; por isso vai depois dele e uma falha aqui não desfaz o registro. */
 async function gravarOrigem(id:string){
  if(origemColeta)return '';
  const atual=origens.get(id);
  const antes=atual?.manual?atual.contextKey||'':'';
  if(fOrigem===antes)return '';
  const r=fOrigem
   ?await db.from('apontamento_origens').upsert({apontamento_id:id,profile_id:userId,contexto:fOrigem,updated_at:new Date().toISOString()})
   :await db.from('apontamento_origens').delete().eq('apontamento_id',id);
  setVersaoOrigem(v=>v+1);
  return r.error?`Registro salvo, mas o programa/site não foi gravado: ${r.error.message}`:'';
 }

 async function saveManual(ev:FormEvent){
  ev.preventDefault();
  const desc=fDesc.trim();

  /* Coleta automática: atividade, horário, data e duração ficam fixos (só
     dá pra mudar pela RPC auditada editar_registro_completo, que este
     formulário não usa) — aqui só destino e descrição são editáveis,
     igual ao modelo de Relatórios. */
  if(travado&&editing){
   if(!desc){setFErr('Informe a atividade.');return}
   setFErr('');setSaving('manual');
   const falhou=(msg:string)=>{setSaving('');setFErr(msg)};
   const textoMudou=desc!==(editing.descricao||'').trim()||fDetalhe.trim()!==(editing.detalhe||'').trim();
   /* Com activity_daily o texto vai pela RPC, que renomeia junto o rótulo da
      atividade capturada — senão a próxima sincronização do agente devolveria
      o nome antigo. Registro de bucket não tem esse espelho: vai direto. */
   const textoPelaRpc=textoMudou&&!semDaily;
   const r1=await db.from('apontamentos').update({
    projeto_id:fProjeto||null,
    empresa_id:fEmpresa||null,
    cliente_id:clienteFixo?null:(fCliente||null),
    tipo:fProjeto||fCliente?'projeto':'interno',
    ...(textoPelaRpc?{}:{descricao:desc,detalhe:fDetalhe.trim()||null}),
   }).eq('id',editing.id);
   if(r1.error)return falhou(explicarErro(r1.error.message));
   if(textoPelaRpc){
    const r2=await db.rpc('editar_atividade_confirmada',{
     p_apontamento_id:editing.id,p_title:desc,p_detail:fDetalhe.trim()||null,
     p_projeto_id:fProjeto||null,p_cliente_id:clienteFixo?null:(fCliente||null),p_empresa_id:fEmpresa||null,
    });
    if(r2.error)return falhou(/function|schema cache/i.test(r2.error.message)
     ?'A edição de atividade da coleta ainda não está disponível no banco (migração editar_atividade_confirmada pendente).'
     :r2.error.message);
   }
   const avisoOrigem=await gravarOrigem(editing.id);
   setSaving('');
   resetForm();
   if(!semData&&fData<from)setFrom(fData); else if(!semData&&fData>to)setTo(fData); else await load();
   if(avisoOrigem)setError(avisoOrigem);
   onDayChanged?.();
   return;
  }

  /* Cronômetro de projeto: textos e empresa vão direto; data e intervalo,
     pela RPC que ajusta sessão e registro na mesma transação. */
  if(sessao&&editing){
   if(!fIni||!fFim){setFErr('Registro de cronômetro precisa de início e fim.');return}
   if(!(spanMin!>0)){setFErr('O fim precisa ser depois do início.');return}
   setFErr('');setSaving('manual');
   const falhou=(msg:string)=>{setSaving('');setFErr(msg)};
   const r1=await db.from('apontamentos').update({
    descricao:desc||null,detalhe:fDetalhe.trim()||null,empresa_id:fEmpresa||null,
    projeto_id:fProjeto||null,cliente_id:clienteFixo?null:(fCliente||null),
    tipo:fProjeto||fCliente?'projeto':'interno',
   }).eq('id',editing.id);
   if(r1.error)return falhou(explicarErro(r1.error.message));
   const iniOrig=editing.hora_inicio?hourInput(editing.hora_inicio):'';
   const fimOrig=editing.hora_fim?hourInput(editing.hora_fim):'';
   if(fData!==editing.data||fIni!==iniOrig||fFim!==fimOrig){
    const stamp=(t:string)=>new Date(`${fData}T${t}:00`).toISOString();
    const r2=await db.rpc('ajustar_horario_cronometro',{p_entry_id:editing.id,p_inicio:stamp(fIni),p_fim:stamp(fFim)});
    if(r2.error)return falhou(explicarErro(r2.error.message));
   }
   const avisoOrigem=await gravarOrigem(editing.id);
   setSaving('');
   resetForm();
   if(!semData&&fData<from)setFrom(fData); else if(!semData&&fData>to)setTo(fData); else await load();
   if(avisoOrigem)setError(avisoOrigem);
   onDayChanged?.();
   return;
  }

  if(exigeHorario&&!porHorario){setFErr('Registro de cronômetro precisa de início e fim.');return}
  if(porHorario&&!(spanMin!>0)){setFErr('O fim precisa ser depois do início.');return}
  const minutos=porHorario?spanMin!:Number(fH||0)*60+Number(fM||0);
  /* Duração não mexida mantém o valor original: registros de segundos
     arredondam para 0 min e seriam recusados ou perderiam os segundos. */
  const manterDuracao=!!editing&&!porHorario&&minutos===minOriginal;
  /* apontamento_finalizado_com_horas: finalizado exige horas_gastas > 0. */
  if(!manterDuracao&&!(minutos>0)){setFErr('Informe uma duração maior que zero, ou use o cronômetro.');return}
  if(!validate(desc))return;
  setFErr('');setSaving('manual');
  const stamp=(t:string)=>new Date(`${fData}T${t}:00`).toISOString();
  const campos={
   ...base(desc),data:fData,status:'finalizado',
   hora_inicio:porHorario?stamp(fIni):null,
   hora_fim:porHorario?stamp(fFim):null,
   /* Em 'ponto' quem manda é o intervalo; enviar horas aqui seria descartado. */
   ...(exigeHorario?{}:{modo:'manual',horas_gastas:manterDuracao?editing!.horas_gastas:minutos/60}),
  };
  const res=editing
   ?await db.from('apontamentos').update(campos).eq('id',editing.id)
   :await db.from('apontamentos').insert(campos).select('id').single();
  if(res.error){setSaving('');setFErr(explicarErro(res.error.message));return}
  const salvoId=editing?editing.id:(res.data as {id:string}|null)?.id;
  const avisoOrigem=salvoId?await gravarOrigem(salvoId):'';
  setSaving('');
  resetForm();
  if(!semData&&fData<from)setFrom(fData); else if(!semData&&fData>to)setTo(fData); else await load();
  if(avisoOrigem)setError(avisoOrigem);
  onDayChanged?.();
 }

 function preencher(e:Entry){
  setFData(e.data);
  setFProjeto(e.projeto_id||'');
  setFCliente(e.cliente_id||'');
  setFEmpresa(e.empresa_id||'');
  setFDesc(e.descricao||'');
  setFDetalhe(e.detalhe||'');
  const inicio=inicioExibido(e),fim=fimExibido(e);
  setFIni(inicio?hourInput(inicio):'');
  setFFim(fim?hourInput(fim):'');
  const min=Math.round(Number(e.horas_gastas??0)*60);
  setFH(String(Math.floor(min/60)));setFM(String(min%60));
  setFOrigem(chaveSimples(origens.get(e.id)?.contextKey));
  setFErr('');setOpen(true);
 }

 function startEdit(e:Entry){setEditing(e);preencher(e)}

 /* Duplicar só pré-preenche um registro novo: nada é gravado até salvar,
    para a cópia não somar horas em dobro sem a pessoa revisar. */
 function duplicar(e:Entry){setEditing(null);preencher(e)}

 /* Iniciar não pergunta nada (começa na hora); a classificação — nome,
    descrição e, se for o caso, projeto/cliente/empresa — acontece só ao
    parar, no modal abaixo. O título provisório só existe pra satisfazer
    chk_projeto_ou_cliente até lá (sem projeto nem cliente, tipo 'interno'
    exige uma descrição). */
 async function startTimer(){
  setFErr('');setTimerErr('');setSaving('timer');
  const today=iso(new Date());
  /* No projeto, o trigger trg_timer_session_guard cria a sessão; o cliente só insere. */
  const {error}=await db.from('apontamentos').insert(projeto
   ?{profile_id:userId,projeto_id:projeto.id,...(cliente?{cliente_id:cliente.id}:{}),data:today,modo:'ponto',
     status:'em_andamento',approval_status:'rascunho',tipo:'projeto',hora_inicio:new Date().toISOString()}
   :{profile_id:userId,data:today,modo:'ponto',status:'em_andamento',approval_status:'rascunho',
     tipo:'interno',descricao:'Cronômetro em andamento',hora_inicio:new Date().toISOString()});
  setSaving('');
  if(error){setTimerErr(explicarErro(error.message));return}
  notifyTimerChanged();
  setNow(Date.now());
  if(!semData&&today>to)setTo(today); else await load();
 }

 async function abrirParar(){
  if(!running)return;
  /* Cronômetro de projeto para pela RPC da sessão e depois é classificado;
     o genérico só é finalizado ao salvar a classificação. */
  if(running.projeto_id){
   setSaving('timer');setTimerErr('');
   const {error}=await db.rpc('stop_project_timer',{p_entry_id:running.id});
   setSaving('');
   if(error){setTimerErr(explicarErro(error.message));return}
   notifyTimerChanged();
  }
  /* O que foi digitado no card do cronômetro vira a atividade sugerida. */
  setPararModoProjeto(!!running.projeto_id);
  setPararEntryId(running.id);/* Cronômetro iniciado por uma tarefa ("Começar") nasce com o título dela;
     o comum nasce com o texto provisório e fica em branco aqui. */
  const descr=running.descricao?.trim()||'';
  setPararTitulo(timerTask.trim()||(descr&&descr!=='Cronômetro em andamento'?descr:''));setPararDetalhe('');setPararErro('');
  setPararDestinoType('projeto');setPararProjectId(running.projeto_id||'');setPararClienteId('');setPararEmpresaId('');
  setPararAberto(true);
  if(running.projeto_id)await load();
 }

 async function salvarParar(){
  if(pararSalvando)return;
  const projetoEscolhido=pararDestinoType==='projeto'?(pararProjectId||null):null;
  const clienteEscolhido=pararDestinoType==='cliente'?(pararClienteId||null):null;
  const empresaEscolhida=pararDestinoType==='empresa'?(pararEmpresaId||null):null;
  if(!pararModoProjeto&&!projetoEscolhido&&!clienteEscolhido&&!empresaEscolhida&&!pararTitulo.trim()){
   setPararErro('Sem projeto, cliente ou empresa, descreva a atividade.');return;
  }
  if(pararModoProjeto){
   if(!pararProjectId){setPararErro('Escolha um projeto.');return}
   setPararSalvando(true);setPararErro('');
   const {error}=await db.rpc('classificar_cronometro_parado',{
    p_entry_id:pararEntryId,p_titulo:pararTitulo.trim()||null,p_detalhe:pararDetalhe.trim()||null,
    p_projeto_id:pararProjectId,
   });
   if(!error&&cliente&&projeto&&pararProjectId===projeto.id){
    const r=await db.from('apontamentos').update({cliente_id:cliente.id}).eq('id',pararEntryId);
    if(r.error){setPararSalvando(false);setPararErro(`Cronômetro salvo, mas sem o cliente: ${explicarErro(r.error.message)}`);await load();return}
   }
   setPararSalvando(false);
   if(error){setPararErro(explicarErro(error.message));return}
   setPararAberto(false);setTimerTask('');
   await load();
   return;
  }
  setPararSalvando(true);setPararErro('');
  const {error}=await db.rpc('finalizar_cronometro_generico',{
   p_entry_id:pararEntryId,p_titulo:pararTitulo.trim()||null,p_detalhe:pararDetalhe.trim()||null,
   p_projeto_id:projetoEscolhido,p_cliente_id:clienteEscolhido,p_empresa_id:empresaEscolhida,
  });
  setPararSalvando(false);
  if(error){setPararErro(explicarErro(error.message));return}
  notifyTimerChanged();
  setPararAberto(false);setTimerTask('');
  await load();
 }

 /* Só aparece pra registro manual aprovado (sem capture_bucket_id): o trigger
    não libera mais hora_inicio/hora_fim pra registro vindo da captura (esse
    horário é derivado da continuidade real capturada, não é pra mexer direto).
    No manual, o trigger só aceita mexer na janela, e apenas se nenhum outro
    campo mudar — por isso o update leva só os dois horários, e o fim é
    derivado da duração para a largura fechar exata. */
 async function salvarAjuste(e:Entry){
  if(!ajuste?.inicio)return;
  setBusyId(e.id);setError('');
  const inicio=new Date(`${e.data}T${ajuste.inicio}:00`);
  const fim=new Date(inicio.getTime()+Number(e.horas_gastas??0)*3600*1000);
  const {error}=await db.from('apontamentos')
   .update({hora_inicio:inicio.toISOString(),hora_fim:fim.toISOString()})
   .eq('id',e.id);
  setBusyId('');
  if(error){setError(explicarErro(error.message));return}
  setAjuste(null);
  await load();
 }

 async function remove(e:Entry){
  const what=e.descricao?.trim()||contexto(e);
  const devolve=voltaParaRevisao(e,splitIds);
  if(!await confirm(devolve
   ?{title:'Devolver para a revisão',
     message:`Tirar "${what}" de ${shortDate(e.data)} dos registros? O tempo volta para a fila de revisão e pode ser registrado de novo; nada é perdido.`,
     confirmLabel:'Devolver'}
   :{title:'Excluir registro',message:`Excluir "${what}" de ${shortDate(e.data)}? Esta ação não pode ser desfeita.`,confirmLabel:'Excluir',danger:true}))return;
  setBusyId(e.id);
  const {error}=devolve
   ?await db.rpc('devolver_registro_para_revisao',{p_apontamento_id:e.id})
   :e.timer_session_id
   ?await db.rpc('delete_timer_session',{p_apontamento_id:e.id})
   :editavel(e)
   ?await db.from('apontamentos').delete().eq('id',e.id)
   :await db.rpc('delete_apontamento_oficial',{p_apontamento_id:e.id});
  setBusyId('');
  if(error){setError(`${devolve?'Não foi possível devolver para a revisão':'Não foi possível excluir'}: ${error.message}`);return}
  await load();
  onDayChanged?.();
 }

 /* ── Derivados ── */
 const total=rows.reduce((s,r)=>s+Number(r.horas_gastas??0),0);
 const drafts=rows.filter(r=>r.approval_status==='rascunho').length;
 const diasComRegistro=new Set(rows.map(r=>r.data)).size;
 const esperado=semData?0:diasUteis(from,to)*HORAS_DIA_UTIL;
 /* Prazo do projeto: quanto do intervalo início→fim já passou. */
 const hojeIso=iso(new Date());
 const prazo=projeto?.dataInicio&&projeto.dataFim&&projeto.dataFim>projeto.dataInicio
  ?Math.min(100,Math.max(0,diasEntre(projeto.dataInicio,hojeIso)/diasEntre(projeto.dataInicio,projeto.dataFim)*100))
  :null;
 const restam=projeto?.dataFim?diasEntre(hojeIso,projeto.dataFim):null;
 const timerOutroProjeto=!!projeto&&!!running&&running.projeto_id!==projeto.id;
 const timerBloqueado=!!projeto&&!running&&projeto.concluido;


 /* Dentro do projeto todo registro tem o mesmo contexto; o que separa é o cliente. */
 const dimensao=useCallback((r:Entry)=>cliente?origemTipo(r):projeto?(r.clientes?.nome||'—'):projetoDe(r),[projeto,cliente]);
 const ctxCount=useMemo(()=>{
  const m=new Map<string,number>();
  rows.forEach(r=>{const c=dimensao(r);m.set(c,(m.get(c)||0)+1)});
  return [...m.entries()].sort((a,b)=>b[1]-a[1]);
 },[rows,dimensao]);
 const horariosCapturados=useMemo(()=>packCapturedEntries(rows,idleGapsByDay),[rows,idleGapsByDay]);
 const inicioExibido=(e:Entry)=>horariosCapturados.get(e.id)?.start_at||e.hora_inicio;
 const fimExibido=(e:Entry)=>horariosCapturados.get(e.id)?.end_at||e.hora_fim;
 const empresasNaLista=useMemo(()=>[...new Set(rows.map(r=>r.empresas?.nome).filter(Boolean) as string[])].sort(),[rows]);

 const visiveis=useMemo(()=>{
  const q=busca.trim().toLowerCase();
  return rows.filter(r=>
   (!filtroEmpresa||r.empresas?.nome===filtroEmpresa)&&
   (filtroCtx===null||dimensao(r)===filtroCtx)&&
   (!soRascunho||r.approval_status==='rascunho')&&
   (!q||[r.descricao,r.detalhe,r.empresas?.nome,r.projetos?.nome,r.clientes?.nome].join(' ').toLowerCase().includes(q)));
 },[rows,busca,filtroEmpresa,filtroCtx,soRascunho,dimensao]);

 /* Ícone do app/site: coleta (daily/bucket) ou escolha manual no formulário. */
 const idsOrigem=useMemo(()=>rows.map(r=>r.id),[rows]);
 const origens=useOrigens(db,idsOrigem,versaoOrigem);
 /* Registro com origem da coleta mantém a dela; o seletor some. */
 const origemEditada=editing?origens.get(editing.id):undefined;
 const origemColeta=!!origemEditada&&!origemEditada.manual;

 const grupos=useMemo(()=>{
  const m=new Map<string,Entry[]>();
  visiveis.forEach(r=>{const g=m.get(r.data);if(g)g.push(r);else m.set(r.data,[r])});
  return [...m.entries()];
 },[visiveis]);
 const maxDia=Math.max(1,...grupos.map(([,g])=>g.reduce((s,r)=>s+Number(r.horas_gastas??0),0)));
 const totalVisivel=visiveis.reduce((s,r)=>s+Number(r.horas_gastas??0),0);

 /* Atividade com mais de 5 minutos pendentes aparece na lista com o ícone de
    revisão, mesmo sem ter virado um apontamento ainda — mas não entra na
    contagem de horas (grupos/totalVisivel acima), que é só o que já foi
    registrado de verdade. */
 const pendentesVisiveis=useMemo(()=>{
  const q=busca.trim().toLowerCase();
  return pendentes.filter(p=>!q||`${p.review_label||p.context_label} ${p.app}`.toLowerCase().includes(q));
 },[pendentes,busca]);
 const pendentesV2Visiveis=useMemo(()=>{
  const q=busca.trim().toLowerCase();
  return pendentesV2.filter(p=>!q||p.review_label.toLowerCase().includes(q));
 },[pendentesV2,busca]);
 type Linha={kind:'real';entry:Entry}|{kind:'pendente';atividade:Activity}|{kind:'pendenteV2';bucket:V2Pending};
 // Horário usado só pra ordenar cada linha dentro do dia — mesmo horário
 // encaixado mostrado na coluna, pra registro e pendente caírem na mesma
 // linha do tempo crescente (sem isso os pendentes ficavam sempre jogados
 // pro fim do dia, depois de registros que começam bem mais tarde).
 const inicioLinha=(l:Linha):number=>{
  if(l.kind==='real'){const t=inicioExibido(l.entry);return t?new Date(t).getTime():Infinity}
  if(l.kind==='pendente'){
   const t=v1BlocksByDay.get(l.atividade.day)?.find(b=>b.context_key===l.atividade.context_key)?.start_at;
   return new Date(t||l.atividade.first_seen_at).getTime();
  }
  const t=v2BlocksByDay.get(l.bucket.day)?.find(b=>b.context_key===l.bucket.context_key)?.start_at;
  return t?new Date(t).getTime():Infinity;
 };
 const diasCombinados=useMemo(()=>{
  const m=new Map<string,Linha[]>();
  for(const [dia,lista] of grupos)m.set(dia,lista.map(entry=>({kind:'real',entry}) as Linha));
  for(const atividade of pendentesVisiveis){
   const g=m.get(atividade.day);
   const linha:Linha={kind:'pendente',atividade};
   if(g)g.push(linha);else m.set(atividade.day,[linha]);
  }
  for(const bucket of pendentesV2Visiveis){
   const g=m.get(bucket.day);
   const linha:Linha={kind:'pendenteV2',bucket};
   if(g)g.push(linha);else m.set(bucket.day,[linha]);
  }
  for(const lista of m.values())lista.sort((a,b)=>inicioLinha(a)-inicioLinha(b));
  return [...m.entries()].sort((a,b)=>b[0].localeCompare(a[0]));
 },[grupos,pendentesVisiveis,pendentesV2Visiveis,v1BlocksByDay,v2BlocksByDay,horariosCapturados]);

 function exportar(lista:Entry[]){
  const head=['Data','Início','Fim','Atividade','Descrição','Empresa','Contexto','Cliente','Duração','Estado'];
  const linhas=lista.map(r=>[
   longDate(r.data),inicioExibido(r)?hhmm(inicioExibido(r)!):'',fimExibido(r)?hhmm(fimExibido(r)!):'',
   r.descricao||'',r.detalhe||'',r.empresas?.nome||'',projetoDe(r),r.clientes?.nome||'',
   hours(r.horas_gastas),APPROVAL[r.approval_status]?.label||r.approval_status,
  ].map(csvCell).join(';'));
  /* BOM + ';': o Excel em pt-BR abre com acentos e colunas certas. */
  const blob=new Blob(['﻿'+[head.join(';'),...linhas].join('\r\n')],{type:'text/csv;charset=utf-8'});
  const a=document.createElement('a');
  a.href=URL.createObjectURL(blob);a.download=`registros_${from}_${to}.csv`;a.click();
  setTimeout(()=>URL.revokeObjectURL(a.href),1000);
 }

 /* Mesma ordem do protótipo aprovado: atividade, horário, empresa, contexto
    (projeto) e cliente. Data, duração e descrição vêm depois porque o
    registro manual sem horário depende deles. */
 const formulario=(
     <form onSubmit={saveManual} className="rg-form">
      <div className="rg-form-fields">
       <label className="rg-fl"><span>Atividade{!travado&&!fProjeto&&!fCliente&&<i> · obrigatória sem contexto e sem cliente</i>}</span>
        <input className="rg-in" type="text" maxLength={200} autoFocus={!travado} disabled={travado} value={fDesc} placeholder="No que você está trabalhando?" onChange={ev=>setFDesc(ev.target.value)}/>
       </label>
       {!origemColeta&&<div className="rg-fl"><span>Programa ou site <i>· opcional, define o ícone</i></span>
        <OrigemPicker value={fOrigem} onChange={setFOrigem} titulo={fDesc}/>
       </div>}
       <div className="rg-form-row">
        <label className="rg-fl"><span>Início</span>
         <input className="rg-in" type="time" disabled={travado} value={fIni} onChange={ev=>setFIni(ev.target.value)}/>
        </label>
        <label className="rg-fl"><span>Fim</span>
         <input className="rg-in" type="time" disabled={travado} value={fFim} onChange={ev=>setFFim(ev.target.value)}/>
        </label>
       </div>
       <label className="rg-fl"><span>Empresa<Link to="/cadastros" className="rg-addref">+ nova</Link></span>
        <select className="rg-in" value={fEmpresa} onChange={ev=>setFEmpresa(ev.target.value)}>
         <option value="">—</option>
         {empresas.map(e=><option key={e.id} value={e.id}>{e.nome}</option>)}
        </select>
       </label>
       <label className="rg-fl"><span>Contexto</span>
        <select className="rg-in" value={fProjeto} onChange={ev=>setFProjeto(ev.target.value)}>
         <option value="">Interno</option>
         {projetos.map(p=><option key={p.id} value={p.id}>{p.nome}</option>)}
        </select>
       </label>
       <label className="rg-fl"><span>Cliente{!clienteFixo&&<Link to="/cadastros" className="rg-addref">+ novo</Link>}</span>
        <select className="rg-in" disabled={!!clienteFixo} value={clienteFixo||fCliente} onChange={ev=>setFCliente(ev.target.value)}>
         <option value="">—</option>
         {clientes.map(c=><option key={c.id} value={c.id}>{c.nome}</option>)}
        </select>
       </label>
       <div className="rg-form-row three">
        <label className="rg-fl"><span>Data</span>
         <input className="rg-in" type="date" disabled={travado} value={fData} onChange={ev=>setFData(ev.target.value)} required/>
        </label>
        <label className="rg-fl"><span>Horas</span>
         <input className="rg-in" type="number" min="0" max="23" disabled={travado}
          value={porHorario?Math.max(0,Math.floor(spanMin!/60)):fH}
          onChange={ev=>mudarDuracao(ev.target.value,porHorario?String(Math.max(0,spanMin!%60)):fM)}/>
        </label>
        <label className="rg-fl"><span>Minutos</span>
         <input className="rg-in" type="number" min="0" max="59" disabled={travado}
          value={porHorario?Math.max(0,spanMin!%60):fM}
          onChange={ev=>mudarDuracao(porHorario?String(Math.max(0,Math.floor(spanMin!/60))):fH,ev.target.value)}/>
        </label>
       </div>
       <label className="rg-fl"><span>Descrição <i>· opcional</i></span>
        <textarea className="rg-in rg-textarea" rows={3} maxLength={2000} value={fDetalhe}
         placeholder="Detalhes que ajudem a lembrar depois" onChange={ev=>setFDetalhe(ev.target.value)}/>
       </label>
       {travado&&<p className="rg-form-note">Veio da coleta do agente: atividade, horário, data e duração ficam fixos aqui. Só projeto, cliente, empresa e descrição podem mudar.</p>}
       {exigeHorario&&<p className="rg-form-note">Cronômetro: mudar horas/minutos ajusta o fim.</p>}
       {fErr&&<p className="grid-notice" style={{borderRadius:6,margin:0,whiteSpace:'pre-line',overflowWrap:'anywhere'}}>{fErr}</p>}
      </div>
      <div className="rg-drawer-actions">
       <button className="rg-btn lg" type="button" onClick={resetForm}>Cancelar</button>
       <button className="rg-btn lg primary" type="submit" disabled={!!saving}>{saving==='manual'?'Salvando…':'Salvar'}</button>
      </div>
     </form>
 );

 const acoes=<div className="rg-headactions">
  <button type="button" className="rg-btn" disabled={!visiveis.length} onClick={()=>exportar(visiveis)} title="Exportar o que está filtrado em CSV">
   <svg viewBox="0 0 24 24"><path d="M12 3v12m0 0-4-4m4 4 4-4M4 21h16"/></svg>Exportar
  </button>
  <button type="button" className="rg-btn primary" onClick={novo}>
   <svg viewBox="0 0 24 24"><path d="M12 5v14M5 12h14"/></svg>Novo registro
  </button>
 </div>;
 return <>
  {topo??(dayOnly?<></>:<PageHead
   eyebrow="REGISTROS CONFIRMADOS"
   title="Registros"
   subtitle="Consulte, filtre e gerencie o tempo que você já confirmou."
   action={acoes}
  />)}

  {!dayOnly&&<section className="rg-kpis">
   {projeto?<>
   <article className="rg-kpi">
    <div className="rg-kpi-label"><i/>{cliente?'Horas deste cliente':'Horas no projeto'}</div>
    <div className="rg-kpi-value">{loading?'—':hours(totalProjeto)}</div>
    <div className="rg-kpi-foot">
     {projeto.dataFim
      ?restam!==null&&restam>=0?<><b>{restam}</b> {restam===1?'dia restante':'dias restantes'} · fim {longDate(projeto.dataFim)}</>:<>Prazo encerrado em {longDate(projeto.dataFim)}</>
      :'Todo o histórico · sem data de fim'}
    </div>
    {prazo!==null&&<div className="rg-progress" title={`${Math.round(prazo)}% do prazo decorrido`}><i style={{width:`${prazo}%`}}/></div>}
   </article>
   <article className="rg-kpi">
    <div className="rg-kpi-label"><i/>{semData?'Todos os dias':'Horas no período'}</div>
    <div className="rg-kpi-value">{loading?'—':hours(total)}</div>
    <div className="rg-kpi-foot"><b>{loading?'…':rows.length}</b> registros · média {diasComRegistro?hoursHM(total/diasComRegistro):'0:00'}/dia</div>
   </article>
   </>:<>
   <article className="rg-kpi">
    <div className="rg-kpi-label"><i/>Horas no período</div>
    <div className="rg-kpi-value">{loading?'—':hours(total)}</div>
    <div className="rg-kpi-foot"><b>{loading?'…':rows.length}</b> registros{esperado>0&&<span title={`${HORAS_DIA_UTIL}h por dia útil do período`}> · meta {esperado}h</span>}</div>
    <div className="rg-progress"><i style={{width:`${esperado?Math.min(100,total/esperado*100):0}%`}}/></div>
   </article>
   <article className="rg-kpi">
    <div className="rg-kpi-label"><i/>Média por dia</div>
    <div className="rg-kpi-value">{loading?'—':diasComRegistro?hoursHM(total/diasComRegistro):'0:00'}</div>
    <div className="rg-kpi-foot">{diasComRegistro} {diasComRegistro===1?'dia':'dias'} com registros</div>
   </article>
   </>}
   <article className="rg-kpi warn">
    <div className="rg-kpi-label"><i/>Em rascunho</div>
    <div className="rg-kpi-value">{loading?'—':drafts}</div>
    <button type="button" className="rg-link" disabled={!drafts} onClick={()=>{setSoRascunho(true);setFiltroCtx(null)}}>Revisar e enviar →</button>
   </article>
   <article className={`rg-kpi rg-timer${running?' running':''}`}>
    <div className="rg-timer-body">
     <div className="rg-kpi-label"><i/>Cronômetro</div>
     <div className="rg-kpi-value">{running?elapsed(running.hora_inicio!,now):'00:00:00'}</div>
     {timerOutroProjeto
      ?<div className="rg-timer-note" title="Só um cronômetro por vez. Pare o atual para iniciar neste projeto.">Rodando em {running?.projetos?.nome||'outra atividade'}</div>
      :timerBloqueado
      ?<div className="rg-timer-note">Projeto concluído</div>
      :<input className="rg-timer-input" value={timerTask} maxLength={200} onChange={ev=>setTimerTask(ev.target.value)}
        placeholder="No que você está trabalhando?" aria-label="Atividade do cronômetro"/>}
    </div>
    {running
     ?<button type="button" className="rg-play" disabled={saving==='timer'} onClick={()=>void abrirParar()} aria-label="Parar cronômetro" title="Parar">
       <svg viewBox="0 0 24 24"><rect x="6" y="6" width="12" height="12" rx="2"/></svg>
      </button>
     :<button type="button" className="rg-play" disabled={saving==='timer'||timerBloqueado} onClick={()=>void startTimer()} aria-label="Iniciar cronômetro" title="Iniciar">
       <svg viewBox="0 0 24 24"><path d="M8 5v14l11-7z"/></svg>
      </button>}
   </article>
  </section>}
  {timerErr&&<p className="grid-notice" style={{borderRadius:6}}>{timerErr}</p>}
  {meio}

  {pararAberto&&<div className="d-confirm-backdrop" role="presentation" onMouseDown={()=>{if(!pararSalvando)setPararAberto(false)}}>
   <section className="d-confirm-dialog d-timer-start" role="dialog" aria-modal="true" aria-label="Classificar cronômetro" onMouseDown={ev=>ev.stopPropagation()}>
    <h3>No que você trabalhou?</h3>
    <label><span>Atividade <i>· opcional</i></span>
     <input className="d-input" type="text" maxLength={200} autoFocus value={pararTitulo}
      placeholder="Ex.: revisão da tela de projetos" onChange={ev=>setPararTitulo(ev.target.value)}/>
    </label>
    <label><span>Descrição <i>· opcional</i></span>
     <input className="d-input" type="text" maxLength={2000} value={pararDetalhe}
      placeholder="Detalhes que ajudem a lembrar depois" onChange={ev=>setPararDetalhe(ev.target.value)}/>
    </label>
    {pararModoProjeto
     ?<label><span>Projeto</span>
       <select className="d-input" value={pararProjectId} onChange={ev=>setPararProjectId(ev.target.value)}>
        {projetos.filter(p=>p.status==='em_andamento'||p.id===pararProjectId).map(p=><option key={p.id} value={p.id}>{p.nome}</option>)}
       </select>
      </label>
     :<>
    <div className="destino-radios">
     <label className="destino-option"><input type="radio" name="registros-parar-nivel1" checked={pararDestinoType==='projeto'} onChange={()=>setPararDestinoType('projeto')}/>Projeto</label>
     <label className="destino-option"><input type="radio" name="registros-parar-nivel1" checked={pararDestinoType!=='projeto'} onChange={()=>setPararDestinoType('nenhum')}/>Outro destino</label>
    </div>
    {pararDestinoType==='projeto'
     ?<label><span>Projeto</span>
       <select className="d-input" value={pararProjectId} onChange={ev=>setPararProjectId(ev.target.value)}>
        <option value="">Selecione um projeto</option>
        {projetos.map(p=><option key={p.id} value={p.id}>{p.nome}</option>)}
       </select>
      </label>
     :<>
      <div className="destino-radios destino-sub">
       <label className="destino-option"><input type="radio" name="registros-parar-nivel2" checked={pararDestinoType==='nenhum'} onChange={()=>setPararDestinoType('nenhum')}/>Interno</label>
       <label className="destino-option"><input type="radio" name="registros-parar-nivel2" checked={pararDestinoType==='cliente'} onChange={()=>setPararDestinoType('cliente')}/>Cliente</label>
       <label className="destino-option"><input type="radio" name="registros-parar-nivel2" checked={pararDestinoType==='empresa'} onChange={()=>setPararDestinoType('empresa')}/>Empresa</label>
      </div>
      {pararDestinoType==='cliente'&&<label><span>Cliente</span>
        <select className="d-input" value={pararClienteId} onChange={ev=>setPararClienteId(ev.target.value)}>
         <option value="">Selecione um cliente</option>
         {clientes.map(c=><option key={c.id} value={c.id}>{c.nome}</option>)}
        </select>
       </label>}
      {pararDestinoType==='empresa'&&<label><span>Empresa</span>
        <select className="d-input" value={pararEmpresaId} onChange={ev=>setPararEmpresaId(ev.target.value)}>
         <option value="">Selecione uma empresa</option>
         {empresas.map(emp=><option key={emp.id} value={emp.id}>{emp.nome}</option>)}
        </select>
       </label>}
     </>}
     </>}
    {pararErro&&<p className="grid-notice" style={{borderRadius:6,margin:'8px 0 0'}}>{pararErro}</p>}
    <div className="d-confirm-actions">
     <button type="button" className="d-btn ghost" disabled={pararSalvando} onClick={()=>setPararAberto(false)}>Fechar</button>
     <button type="button" className="d-btn" disabled={pararSalvando} onClick={()=>void salvarParar()}>{pararSalvando?'Salvando…':'Salvar'}</button>
    </div>
   </section>
  </div>}

  {!projeto&&!cliente&&(dayOnly||from===to||to===iso(new Date()))&&<PassiveReview day={dayOnly||to} onChanged={()=>{void load();onDayChanged?.()}}/>}
  <section className={`rg-panel${dayOnly?' rg-day-report-panel':''}`}>
   {(projeto||dayOnly)&&<div className="rg-panelhead">
    <h2>Registros oficiais <small>{rows.length} {rows.length===1?'atividade':'atividades'}</small></h2>
    {!dayOnly&&acoes}
   </div>}
   {!dayOnly&&<div className="rg-toolbar">
    <div className="rg-seg" role="group" aria-label="Período">
     {((projeto?[['todos','Todos']]:[]).concat([['hoje','Hoje'],['semana','Semana'],['mes','Mês'],['personalizado','Personalizado']]) as [Preset,string][]).map(([p,l])=>
      <button key={p} type="button" className={preset===p?'on':''} onClick={()=>aplicarPreset(p)}>{l}</button>)}
    </div>
    <div className="rg-field">
     <svg viewBox="0 0 24 24"><rect x="3" y="5" width="18" height="16" rx="2"/><path d="M3 10h18M8 3v4M16 3v4"/></svg>
     <input ref={fromRef} type="date" value={semData?'':from} max={to} aria-label="De" onChange={ev=>{setPreset('personalizado');setFrom(ev.target.value)}}/>
     <span className="rg-sep">→</span>
     <input type="date" value={semData?'':to} min={from} aria-label="Até" onChange={ev=>{setPreset('personalizado');setTo(ev.target.value)}}/>
    </div>
    <div className="rg-field rg-search">
     <svg viewBox="0 0 24 24"><circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/></svg>
     <input value={busca} onChange={ev=>setBusca(ev.target.value)} placeholder="Buscar atividade, empresa, contexto…" aria-label="Buscar"/>
    </div>
    <div className="rg-field">
     <select value={filtroEmpresa} onChange={ev=>setFiltroEmpresa(ev.target.value)} aria-label="Empresa">
      <option value="">Todas as empresas</option>
      {empresasNaLista.map(e=><option key={e} value={e}>{e}</option>)}
     </select>
    </div>
   </div>}

   {!dayOnly&&<div className="rg-chips">
    <span className="rg-muted">{cliente?'Origem':projeto?'Cliente':'Contexto'}</span>
    <button type="button" className={`rg-chip${filtroCtx===null?' on':''}`} onClick={()=>setFiltroCtx(null)}>Todos <span>{rows.length}</span></button>
    {ctxCount.map(([c,n])=>
     <button key={c} type="button" className={`rg-chip${filtroCtx===c?' on':''}`} onClick={()=>setFiltroCtx(filtroCtx===c?null:c)}>
      <i style={{background:colorOf(c)}}/>{c==='—'?(projeto?'Sem cliente':'Sem contexto'):c} <span>{n}</span>
     </button>)}
    <span className="rg-spacer"/>
    <button type="button" className={`rg-chip${soRascunho?' on':''}`} onClick={()=>setSoRascunho(v=>!v)}>Só rascunhos <span>{drafts}</span></button>
   </div>}

   {error&&<p className="grid-notice" style={{borderRadius:6,margin:'12px 16px'}}>{error}</p>}

   {loading
    ?<div className="rg-empty">Carregando seus registros…</div>
    :rows.length===0&&pendentesVisiveis.length===0&&pendentesV2Visiveis.length===0
    ?<div className="rg-empty">{dayOnly?'Nenhum registro neste dia. Use “Registrar tempo” para adicionar um.':'Nenhum registro neste período.'}</div>
    :<div className="rg-tablewrap"><table className="rg-table">
      <thead>
       <tr>
        <th>Horário</th><th>Atividade</th><th>Empresa</th><th>{projeto?'Origem':'Contexto'}</th><th>Cliente</th>
        <th className="r">Duração</th><th>Estado</th><th className="r rg-opscol"/>
       </tr>
      </thead>
      <tbody>
       {diasCombinados.length===0&&<tr><td colSpan={8}><div className="rg-empty">Nenhum registro encontrado para esses filtros.</div></td></tr>}
       {diasCombinados.map(([dia,lista])=>{
        const tDia=lista.reduce((s,r)=>r.kind==='real'?s+Number(r.entry.horas_gastas??0):s,0);
        return [
         <tr key={dia} className="rg-day"><td colSpan={8}><div>
          <span className="rg-day-name">{dayLabel(dia)}</span>
          <span className="rg-day-date">{longDate(dia)}</span>
          <span className="rg-day-bar"><i style={{width:`${tDia/maxDia*100}%`}}/></span>
          <span className="rg-day-total">{lista.length} {lista.length===1?'item':'itens'} · <b>{hours(tDia)}</b></span>
         </div></td></tr>,
         ...lista.map(linha=>{
          if(linha.kind==='pendente'){
           const a=linha.atividade;
           const pendSeconds=Number(a.detected_seconds)-Number(a.confirmed_seconds);
           const titulo=a.review_label||a.context_label;
           // Horário encaixado (packSequentially): cai pro horário real só se
           // o dia ainda não tiver o detalhe minuto a minuto por algum motivo.
           // Contexto usado nos dois lados de uma pausa real vira mais de um
           // cartão (aggregateByContext) -- pega o mais recente, a sessão que
           // faz mais sentido revisar agora.
           const blocosContexto=v1BlocksByDay.get(a.day)?.filter(b=>b.context_key===a.context_key);
           const bloco=blocosContexto?.[blocosContexto.length-1];
           const periodo=bloco?{start:bloco.start_at,end:bloco.end_at}:{start:a.first_seen_at,end:a.last_seen_at};
           const alvo=bloco?{...a,first_seen_at:bloco.start_at,last_seen_at:bloco.end_at}:a;
           const revisar=()=>setReviewing(alvo);
           return <tr key={`pend:${a.day}:${a.context_key}`} className="rg-item rg-item-pendente">
            <td className="c-time"><span className="rg-time">{hhmm(periodo.start)} – {hhmm(periodo.end)}</span></td>
            <td className="c-act"><div className="rg-act">
             <AppIcon titulo={titulo} origem={undefined} cor={colorOf(titulo)}/>
             <div className="rg-act-text">
              <div className="rg-act-t" title={titulo}>{titulo}</div>
              <div className="rg-act-s">{a.app}{a.project_hint&&a.project_hint!=='A classificar'?` · ${a.project_hint}`:''}</div>
             </div>
            </div></td>
            <td className="c-emp"><span className="rg-none">—</span></td>
            <td className="c-ctx"><span className="rg-none">—</span></td>
            <td className="c-cli"><span className="rg-none">—</span></td>
            <td className="c-dur r"><span className="rg-dur">{hours(pendSeconds/3600)}</span></td>
            <td className="c-st"><span className="rg-status pend">Pendente</span></td>
            <td className="c-ops r"><div className="rg-ops">
             <button type="button" className="rg-icon" onClick={revisar} title="Revisar e registrar">
              <svg viewBox="0 0 24 24"><path d="M1 12s4-7 11-7 11 7 11 7-4 7-11 7-11-7-11-7Z"/><circle cx="12" cy="12" r="3"/></svg></button>
             <button type="button" className="rg-icon" onClick={()=>setSplitting(alvo)} title="Dividir">
              <svg viewBox="0 0 24 24"><path d="M12 3v18"/><path d="M4 8h5M4 16h5M15 8h5M15 16h5"/></svg></button>
            </div></td>
           </tr>;
          }
          if(linha.kind==='pendenteV2'){
           const b=linha.bucket;
           // Contexto usado nos dois lados de uma pausa real vira mais de um
           // cartão -- pega o mais recente (ver comentário acima no V1).
           const blocosV2=v2BlocksByDay.get(b.day)?.filter(bl=>bl.context_key===b.context_key);
           const blocoV2=blocosV2?.[blocosV2.length-1];
           return <tr key={`pendv2:${b.id}`} className="rg-item rg-item-pendente">
            <td className="c-time">{blocoV2?<span className="rg-time">{hhmm(blocoV2.start_at)} – {hhmm(blocoV2.end_at)}</span>:<span className="rg-time none">captura V2</span>}</td>
            <td className="c-act"><div className="rg-act">
             <AppIcon titulo={b.review_label} origem={undefined} cor={colorOf(b.review_label)}/>
             <div className="rg-act-text">
              <div className="rg-act-t" title={b.review_label}>{b.review_label}</div>
              <div className="rg-act-s">Captura automática por projeto</div>
             </div>
            </div></td>
            <td className="c-emp"><span className="rg-none">—</span></td>
            <td className="c-ctx"><span className="rg-none">—</span></td>
            <td className="c-cli"><span className="rg-none">—</span></td>
            <td className="c-dur r"><span className="rg-dur">{hours(Number(b.accounted_seconds)/3600)}</span></td>
            <td className="c-st"><span className="rg-status pend">Pendente</span></td>
            <td className="c-ops r"><div className="rg-ops">
             <button type="button" className="rg-icon" onClick={()=>setReviewingV2(b)} title="Revisar e registrar">
              <svg viewBox="0 0 24 24"><path d="M1 12s4-7 11-7 11 7 11 7-4 7-11 7-11-7-11-7Z"/><circle cx="12" cy="12" r="3"/></svg></button>
             <button type="button" className="rg-icon" onClick={()=>setSplittingV2(b)} title="Dividir">
              <svg viewBox="0 0 24 24"><path d="M12 3v18"/><path d="M4 8h5M4 16h5M15 8h5M15 16h5"/></svg></button>
            </div></td>
           </tr>;
          }
          const e=linha.entry;
          const st=APPROVAL[e.approval_status]||{label:e.approval_status,cls:'sent'};
          const titulo=e.descricao?.trim()||'';
          const cor=colorOf(titulo||'?');
          const ctx=projetoDe(e);
          return <tr key={e.id} className={`rg-item${editing?.id===e.id?' editing':''}`}>
           <td className="c-time">
            {ajuste?.id===e.id
             ?<span className="rg-ajuste">
               <input className="d-input" type="time" autoFocus value={ajuste.inicio} onChange={ev=>setAjuste({id:e.id,inicio:ev.target.value})}
                onKeyDown={ev=>{if(ev.key==='Enter')void salvarAjuste(e);if(ev.key==='Escape')setAjuste(null)}}/>
               <button type="button" className="rg-icon ok" disabled={busyId===e.id} onClick={()=>void salvarAjuste(e)} title="Salvar horário">
                <svg viewBox="0 0 24 24"><path d="m5 12 5 5L20 7"/></svg></button>
               <button type="button" className="rg-icon" onClick={()=>setAjuste(null)} title="Cancelar">
                <svg viewBox="0 0 24 24"><path d="M6 6l12 12M18 6 6 18"/></svg></button>
              </span>
             :e.hora_inicio
              ?<span className="rg-time" title={horariosCapturados.has(e.id)?'Horário encaixado pela captura':undefined}>{hhmm(inicioExibido(e)!)}{fimExibido(e)&&` – ${hhmm(fimExibido(e)!)}`}</span>
              :<span className="rg-time none">sem horário</span>}
           </td>
           <td className="c-act"><div className="rg-act">
            <AppIcon titulo={titulo} origem={origens.get(e.id)} cor={cor}/>
            <div className="rg-act-text">
             <div className="rg-act-t" title={titulo}>{titulo||<i>Sem descrição</i>}</div>
             <div className="rg-act-s" title={origem(e)}>{origem(e)}</div>
            </div>
           </div></td>
           <td className="c-emp">{e.empresas?.nome?<span className="rg-tag">{e.empresas.nome}</span>:<span className="rg-none">—</span>}</td>
           <td className="c-ctx">{projeto?<span className="rg-tag">{origemTipo(e)}</span>:ctx==='—'?<span className="rg-none">—</span>:<span className="rg-tag"><i style={{background:colorOf(ctx)}}/>{ctx}</span>}</td>
           <td className="c-cli">{e.clientes?.nome?<span className="rg-tag">{e.clientes.nome}</span>:<span className="rg-none">—</span>}</td>
           <td className="c-dur r"><span className="rg-dur">{hours(e.horas_gastas)}</span></td>
           <td className="c-st"><span className={`rg-status ${st.cls}`}>{st.label}</span></td>
           <td className="c-ops r"><div className="rg-ops">
            {(editavel(e)||soClassifica(e))&&<button type="button" className="rg-icon" disabled={busyId===e.id} onClick={()=>startEdit(e)} title="Editar">
             <svg viewBox="0 0 24 24"><path d="M4 20h4L19 9l-4-4L4 16v4z"/></svg></button>}
            {soClassifica(e)&&!e.capture_bucket_id&&<button type="button" className="rg-icon" onClick={()=>setAjuste({id:e.id,inicio:e.hora_inicio?hourInput(e.hora_inicio):'09:00'})} title="Ajustar horário">
             <svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/></svg></button>}
            <button type="button" className="rg-icon" onClick={()=>duplicar(e)} title="Duplicar como novo registro">
             <svg viewBox="0 0 24 24"><rect x="8" y="8" width="12" height="12" rx="2"/><path d="M16 8V5a1 1 0 0 0-1-1H5a1 1 0 0 0-1 1v10a1 1 0 0 0 1 1h3"/></svg></button>
            {podeExcluir(e,splitIds)&&<button type="button" className={`rg-icon${voltaParaRevisao(e,splitIds)?'':' danger'}`} disabled={busyId===e.id} onClick={()=>void remove(e)} title={voltaParaRevisao(e,splitIds)?'Devolver para a fila de revisão':'Excluir'}>
             <svg viewBox="0 0 24 24"><path d="M4 7h16M10 11v6M14 11v6M6 7l1 13h10l1-13M9 7V4h6v3"/></svg></button>}
           </div></td>
          </tr>;
         }),
        ];
       })}
      </tbody>
     </table></div>}
   <div className="rg-foot">
    <span>Exibindo {visiveis.length} de {rows.length} registros</span>
    <span>Total filtrado: <b>{hours(totalVisivel)}</b></span>
   </div>
  </section>

  {!dayOnly&&<p className="d-note">O cronômetro grava um intervalo contínuo: ao parar, as horas entram no total. {projeto?' O total do projeto considera todo o histórico e não muda com o filtro.':''} Registros da coleta automática por bucket não podem ser excluídos.</p>}

  <div className={`rg-scrim${open?' show':''}`} onMouseDown={resetForm}/>
  <aside className={`rg-drawer${open?' show':''}`} aria-label={editing?'Editar registro':'Novo registro'} aria-hidden={!open}>
   <div className="rg-drawer-head">
    <div className="d-eyebrow">REGISTRO</div>
    <h3>{editing?'Editar registro':'Novo registro'}</h3>
   </div>
   {open&&formulario}
  </aside>
  {reviewing&&<PendingReviewDialog db={db} row={reviewing} projects={projetos} clients={clientes} empresas={empresas}
   onClose={()=>setReviewing(null)}
   onSaved={()=>{setReviewing(null);void load()}}/>}
  {reviewingV2&&<PendingReviewDialogV2 db={db} bucket={reviewingV2} block={v2BlocksByDay.get(reviewingV2.day)?.find(bl=>bl.context_key===reviewingV2.context_key)} projects={projetos} clients={clientes} empresas={empresas}
   onClose={()=>setReviewingV2(null)}
   onSaved={()=>{setReviewingV2(null);void load()}}/>}
  {splitting&&<SplitActivityDialog db={db} row={splitting} projects={projetos} clients={clientes} empresas={empresas} pending onClose={()=>setSplitting(null)} onSaved={()=>{setSplitting(null);void load();onDayChanged?.()}}/>}
  {splittingV2&&<SplitActivityDialog db={db} bucket={splittingV2} day={splittingV2.day} projects={projetos} clients={clientes} empresas={empresas} pending onClose={()=>setSplittingV2(null)} onSaved={()=>{setSplittingV2(null);void load();onDayChanged?.()}}/>}
  {dialog}
 </>;
}
