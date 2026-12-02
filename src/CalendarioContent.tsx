import {useCallback,useEffect,useMemo,useRef,useState} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {useConfirm} from './DashboardLayout';
import {CriarEventoForm,EventoDetalhe} from './ObrigacoesContent';
import {TarefaDetalhe,carregarTarefas,type Tarefa} from './TarefaDetalhe';
import {TarefaChip} from './TeamContent';
import {onTimerChanged} from './timerBus';

type Status='pendente'|'em_execucao'|'concluido'|'cancelado';
type Evento={
 id:string;cliente_id:string;tipo_obrigacao_id:string;responsavel_id:string;
 status:Status;vencimento:string|null;descricao:string|null;
};
type Ref={id:string;nome:string};
type Pessoa={id:string;full_name:string};

const DIAS_SEMANA=['Dom','Seg','Ter','Qua','Qui','Sex','Sáb'];
const MESES=['Janeiro','Fevereiro','Março','Abril','Maio','Junho','Julho','Agosto','Setembro','Outubro','Novembro','Dezembro'];

const iso=(d:Date)=>[d.getFullYear(),String(d.getMonth()+1).padStart(2,'0'),String(d.getDate()).padStart(2,'0')].join('-');

function gerarGrade(mes:Date):Date[]{
 const primeiroDia=new Date(mes.getFullYear(),mes.getMonth(),1);
 const ultimoDia=new Date(mes.getFullYear(),mes.getMonth()+1,0);
 const inicio=new Date(primeiroDia);
 inicio.setDate(inicio.getDate()-inicio.getDay());
 const fim=new Date(ultimoDia);
 fim.setDate(fim.getDate()+(6-fim.getDay()));
 const dias:Date[]=[];
 for(let d=new Date(inicio);d<=fim;d.setDate(d.getDate()+1)){
  dias.push(new Date(d));
 }
 return dias;
}

type PainelAberto={tipo:'criar';data:string}|{tipo:'detalhe';eventoId:string}|null;

export function CalendarioContent({db,userId}:{db:SupabaseClient;userId:string}){
 const [eventos,setEventos]=useState<Evento[]>([]);
 const [clientes,setClientes]=useState<Ref[]>([]);
 const [tipos,setTipos]=useState<Ref[]>([]);
 const [pessoas,setPessoas]=useState<Pessoa[]>([]);
 const [loading,setLoading]=useState(true);
 const [erro,setErro]=useState('');
 const [mesAtual,setMesAtual]=useState(()=>{const d=new Date();return new Date(d.getFullYear(),d.getMonth(),1)});
 const [painel,setPainel]=useState<PainelAberto>(null);
 const arrastando=useRef('');
 /* Tarefas atribuídas pelo gestor: aparecem no dia de início; "Começar"
    abre o cronômetro já vinculado à tarefa. */
 const [tarefas,setTarefas]=useState<Tarefa[]>([]);
 const [tarefaAberta,setTarefaAberta]=useState<Tarefa|null>(null);
 const [cronometroRodando,setCronometroRodando]=useState(false);
 const {confirm,dialog}=useConfirm();

 const load=useCallback(async()=>{
  setLoading(true);
  const [ev,c,t,p]=await Promise.all([
   db.from('eventos').select('id,cliente_id,tipo_obrigacao_id,responsavel_id,status,vencimento,descricao'),
   db.from('clientes').select('id,nome').order('nome'),
   db.from('tipos_obrigacao').select('id,nome').eq('ativo',true).order('nome'),
   db.from('profiles').select('id,full_name').order('full_name'),
  ]);
  if(ev.error){setErro(ev.error.message)}else{setEventos((ev.data||[]) as Evento[])}
  const [ts,rod]=await Promise.all([
   carregarTarefas(db,userId).catch(()=>[] as Tarefa[]),
   db.from('apontamentos').select('id').eq('profile_id',userId).eq('status','em_andamento').limit(1),
  ]);
  setTarefas(ts);setCronometroRodando(!!rod.data?.length);
  setClientes((c.data||[]) as Ref[]);
  setTipos((t.data||[]) as Ref[]);
  setPessoas((p.data||[]) as Pessoa[]);
  setLoading(false);
 },[db,userId]);

 useEffect(()=>{void load()},[load]);
 /* Parar o cronômetro em outra tela muda as horas e o estado das tarefas. */
 useEffect(()=>onTimerChanged(()=>void load()),[load]);

 const nomeCliente=(id:string)=>clientes.find(c=>c.id===id)?.nome||'—';
 const nomeTipo=(id:string)=>tipos.find(t=>t.id===id)?.nome||'—';
 const nomePessoa=(id:string)=>pessoas.find(p=>p.id===id)?.full_name||'—';

 const eventosPorDia=useMemo(()=>{
  const m=new Map<string,Evento[]>();
  eventos.forEach(e=>{
   if(!e.vencimento)return;
   const lista=m.get(e.vencimento)||[];
   lista.push(e);
   m.set(e.vencimento,lista);
  });
  return m;
 },[eventos]);

 const dias=useMemo(()=>gerarGrade(mesAtual),[mesAtual]);

 function mesAnterior(){setMesAtual(m=>new Date(m.getFullYear(),m.getMonth()-1,1))}
 function proximoMes(){setMesAtual(m=>new Date(m.getFullYear(),m.getMonth()+1,1))}
 function abrirCriar(dataClicada:string){setPainel({tipo:'criar',data:dataClicada})}
 function abrirDetalhe(id:string){setPainel({tipo:'detalhe',eventoId:id})}
 function fecharPainel(){setPainel(null)}

 async function soltar(diaChave:string){
  const id=arrastando.current;
  arrastando.current='';
  if(!id)return;
  const evento=eventos.find(e=>e.id===id);
  if(!evento||evento.vencimento===diaChave)return;
  setErro('');
  const {error}=await db.from('eventos').update({vencimento:diaChave}).eq('id',id);
  if(error){setErro(error.message);return}
  // Se o evento arrastado é o mesmo que está aberto no painel de detalhe, fecha o painel:
  // ele guarda o vencimento antigo no estado local e salvar por cima reverteria o reagendamento.
  if(painel?.tipo==='detalhe'&&painel.eventoId===id)fecharPainel();
  await load();
 }

 const eventoSelecionado=painel?.tipo==='detalhe'?eventos.find(e=>e.id===painel.eventoId):undefined;

 return <>
  {erro&&<p className="grid-notice" style={{borderRadius:6}}>{erro}</p>}

  {painel?.tipo==='criar'&&
   <CriarEventoForm key={`criar-${painel.data}`} db={db} clientes={clientes} tipos={tipos} pessoas={pessoas} userId={userId}
    vencimentoInicial={painel.data}
    onDone={()=>{void load();fecharPainel()}} onError={setErro}/>}
  {painel?.tipo==='detalhe'&&eventoSelecionado&&
   <EventoDetalhe key={painel.eventoId} evento={eventoSelecionado} db={db} userId={userId} clientes={clientes} tipos={tipos} pessoas={pessoas}
    nomeCliente={nomeCliente} nomeTipo={nomeTipo} nomePessoa={nomePessoa} confirm={confirm}
    onFechar={fecharPainel} onSalvo={()=>void load()} onError={setErro}/>}

  <section className="d-card d-pad">
   <div className="d-panelhead">
    <h2>{MESES[mesAtual.getMonth()]} {mesAtual.getFullYear()}</h2>
    <div style={{display:'flex',gap:8}}>
     <button className="d-btn ghost" onClick={mesAnterior}>‹ Anterior</button>
     <button className="d-btn ghost" onClick={proximoMes}>Próximo ›</button>
    </div>
   </div>
   {loading
    ?<p style={{color:'var(--muted)',fontSize:11,padding:'14px 0'}}>Carregando…</p>
    :<div className="cal-grid">
      {DIAS_SEMANA.map(d=><div key={d} className="cal-weekday">{d}</div>)}
      {dias.map(d=>{
       const chave=iso(d);
       const foraDoMes=d.getMonth()!==mesAtual.getMonth();
       const eventosDoDia=eventosPorDia.get(chave)||[];
       return <div key={chave} className={`cal-day${foraDoMes?' out':''}`}
        onDragOver={ev=>ev.preventDefault()}
        onDrop={ev=>{ev.preventDefault();void soltar(chave)}}
        onClick={()=>abrirCriar(chave)}>
        <span className="cal-daynum">{d.getDate()}</span>
        {eventosDoDia.map(e=><div key={e.id} className={`cal-evento status-${e.status}`}
         draggable
         onDragStart={ev=>{ev.stopPropagation();ev.dataTransfer.setData('text/plain',e.id);ev.dataTransfer.effectAllowed='move';arrastando.current=e.id}}
         onDragEnd={ev=>{ev.stopPropagation();arrastando.current=''}}
         onClick={ev=>{ev.stopPropagation();abrirDetalhe(e.id)}}>
         {nomeCliente(e.cliente_id)} · {nomeTipo(e.tipo_obrigacao_id)}
        </div>)}
        {tarefas.filter(t=>t.data_inicio===chave).map(t=><TarefaChip key={t.id} t={t} onAbrir={setTarefaAberta}/>)}
        {tarefas.filter(t=>t.prazo===chave&&t.prazo!==t.data_inicio&&t.status!=='concluida').map(t=>
         <button key={`e${t.id}`} type="button" className="tm-ev due" title={t.titulo} onClick={ev=>{ev.stopPropagation();setTarefaAberta(t)}}>Entrega: {t.titulo}</button>)}
       </div>;
      })}
     </div>}
  </section>
  <div className={`rg-scrim${tarefaAberta?' show':''}`} onMouseDown={()=>setTarefaAberta(null)}/>
  <aside className={`rg-drawer${tarefaAberta?' show':''}`} aria-hidden={!tarefaAberta}>
   {tarefaAberta&&<TarefaDetalhe key={tarefaAberta.id} db={db} tarefa={tarefaAberta} modo="pessoa" cronometroRodando={cronometroRodando}
    onFechar={()=>setTarefaAberta(null)} onMudou={()=>void load()}/>}
  </aside>
  {dialog}
 </>;
}
