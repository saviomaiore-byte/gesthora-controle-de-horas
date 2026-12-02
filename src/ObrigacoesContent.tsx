import {useCallback,useEffect,useState} from 'react';
import type {FormEvent} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {useConfirm} from './DashboardLayout';

type Status='pendente'|'em_execucao'|'concluido'|'cancelado';
const STATUS_LABELS:Record<Status,string>={pendente:'Pendente',em_execucao:'Em execução',concluido:'Concluído',cancelado:'Cancelado'};
const STATUS_LIST:Status[]=['pendente','em_execucao','concluido','cancelado'];

type Evento={
 id:string;cliente_id:string;tipo_obrigacao_id:string;responsavel_id:string;
 status:Status;vencimento:string|null;descricao:string|null;
};
type Ref={id:string;nome:string};
type Pessoa={id:string;full_name:string};
type Apontamento={
 id:string;data:string;descricao:string|null;horas_gastas:number|null;
 hora_inicio:string|null;hora_fim:string|null;modo:string;status:string;
};

const iso=(d:Date)=>[d.getFullYear(),String(d.getMonth()+1).padStart(2,'0'),String(d.getDate()).padStart(2,'0')].join('-');
const clock=(s:number)=>[Math.floor(s/3600),Math.floor(s/60)%60,Math.floor(s)%60]
 .map(n=>String(n).padStart(2,'0')).join(':');

export function ObrigacoesContent({db,userId}:{db:SupabaseClient;userId:string}){
 const [eventos,setEventos]=useState<Evento[]>([]);
 const [clientes,setClientes]=useState<Ref[]>([]);
 const [tipos,setTipos]=useState<Ref[]>([]);
 const [pessoas,setPessoas]=useState<Pessoa[]>([]);
 const [loading,setLoading]=useState(true);
 const [erro,setErro]=useState('');
 const [filtroStatus,setFiltroStatus]=useState('');
 const [filtroCliente,setFiltroCliente]=useState('');
 const [filtroTipo,setFiltroTipo]=useState('');
 const [filtroResponsavel,setFiltroResponsavel]=useState('');
 const [abertoId,setAbertoId]=useState('');
 const [carteiras,setCarteiras]=useState<Ref[]>([]);
 const {confirm,dialog}=useConfirm();

 const load=useCallback(async()=>{
  setLoading(true);
  const [ev,c,t,p,cart]=await Promise.all([
   db.from('eventos').select('id,cliente_id,tipo_obrigacao_id,responsavel_id,status,vencimento,descricao').order('vencimento',{ascending:true,nullsFirst:false}),
   db.from('clientes').select('id,nome').order('nome'),
   db.from('tipos_obrigacao').select('id,nome').eq('ativo',true).order('nome'),
   db.from('profiles').select('id,full_name').order('full_name'),
   db.from('carteiras').select('id,nome').order('nome'),
  ]);
  if(ev.error){setErro(ev.error.message)}else{setEventos((ev.data||[]) as Evento[])}
  setClientes((c.data||[]) as Ref[]);
  setTipos((t.data||[]) as Ref[]);
  setPessoas((p.data||[]) as Pessoa[]);
  setCarteiras((cart.data||[]) as Ref[]);
  setLoading(false);
 },[db]);

 useEffect(()=>{void load()},[load]);

 const nomeCliente=(id:string)=>clientes.find(c=>c.id===id)?.nome||'—';
 const nomeTipo=(id:string)=>tipos.find(t=>t.id===id)?.nome||'—';
 const nomePessoa=(id:string)=>pessoas.find(p=>p.id===id)?.full_name||'—';

 const visiveis=eventos.filter(e=>
  (!filtroStatus||e.status===filtroStatus)&&(!filtroCliente||e.cliente_id===filtroCliente)&&
  (!filtroTipo||e.tipo_obrigacao_id===filtroTipo)&&(!filtroResponsavel||e.responsavel_id===filtroResponsavel)
 );

 return <>
  <CriarEventoForm db={db} clientes={clientes} tipos={tipos} pessoas={pessoas} userId={userId}
   onDone={()=>void load()} onError={setErro}/>

  <CriarLoteForm db={db} carteiras={carteiras} tipos={tipos} pessoas={pessoas} userId={userId}
   onDone={()=>void load()} onError={setErro}/>

  {erro&&<p className="grid-notice" style={{borderRadius:6}}>{erro}</p>}

  <section className="d-card d-pad">
   <div className="d-panelhead">
    <h2>Eventos</h2>
    <small>{loading?'CARREGANDO':`${visiveis.length} DE ${eventos.length}`}</small>
   </div>
   <div className="d-refform" style={{marginBottom:12}}>
    <select className="d-input" value={filtroStatus} onChange={ev=>setFiltroStatus(ev.target.value)}>
     <option value="">Todos os status</option>
     {STATUS_LIST.map(s=><option key={s} value={s}>{STATUS_LABELS[s]}</option>)}
    </select>
    <select className="d-input" value={filtroCliente} onChange={ev=>setFiltroCliente(ev.target.value)}>
     <option value="">Todos os clientes</option>
     {clientes.map(c=><option key={c.id} value={c.id}>{c.nome}</option>)}
    </select>
    <select className="d-input" value={filtroTipo} onChange={ev=>setFiltroTipo(ev.target.value)}>
     <option value="">Todos os tipos</option>
     {tipos.map(t=><option key={t.id} value={t.id}>{t.nome}</option>)}
    </select>
    <select className="d-input" value={filtroResponsavel} onChange={ev=>setFiltroResponsavel(ev.target.value)}>
     <option value="">Todos os responsáveis</option>
     {pessoas.map(p=><option key={p.id} value={p.id}>{p.full_name}</option>)}
    </select>
   </div>
   {loading
    ?<p style={{color:'var(--muted)',fontSize:11,padding:'14px 0'}}>Carregando…</p>
    :visiveis.length===0
    ?<p style={{color:'var(--muted)',fontSize:11,padding:'14px 0'}}>Nenhum evento encontrado.</p>
    :visiveis.map(e=>abertoId===e.id
     ?<EventoDetalhe key={e.id} evento={e} db={db} userId={userId} clientes={clientes} tipos={tipos} pessoas={pessoas}
       nomeCliente={nomeCliente} nomeTipo={nomeTipo} nomePessoa={nomePessoa} confirm={confirm}
       onFechar={()=>setAbertoId('')} onSalvo={()=>void load()} onError={setErro}/>
     :<div className="d-line" key={e.id}>
       <div>
        <b>{nomeCliente(e.cliente_id)} · {nomeTipo(e.tipo_obrigacao_id)}</b>
        <small>{STATUS_LABELS[e.status]} · Responsável: {nomePessoa(e.responsavel_id)}
         {e.vencimento?` · Vence em ${new Date(e.vencimento+'T00:00:00').toLocaleDateString('pt-BR')}`:''}
         {e.descricao?` · ${e.descricao}`:''}</small>
       </div>
       <button className="d-btn ghost" onClick={()=>setAbertoId(e.id)}>Abrir</button>
      </div>
    )}
   {dialog}
  </section>
 </>;
}

export function CriarEventoForm({db,clientes,tipos,pessoas,userId,onDone,onError,vencimentoInicial}:{
 db:SupabaseClient;clientes:Ref[];tipos:Ref[];pessoas:Pessoa[];userId:string;
 onDone:()=>void;onError:(msg:string)=>void;vencimentoInicial?:string;
}){
 const [clienteId,setClienteId]=useState('');
 const [tipoId,setTipoId]=useState('');
 const [responsavelId,setResponsavelId]=useState(userId);
 const [vencimento,setVencimento]=useState(vencimentoInicial||'');
 const [descricao,setDescricao]=useState('');
 const [salvando,setSalvando]=useState(false);

 async function criar(ev:FormEvent){
  ev.preventDefault();
  if(!clienteId){onError('Escolha um cliente.');return}
  if(!tipoId){onError('Escolha um tipo de obrigação.');return}
  onError('');
  setSalvando(true);
  const {error}=await db.from('eventos').insert({
   cliente_id:clienteId,tipo_obrigacao_id:tipoId,responsavel_id:responsavelId,
   vencimento:vencimento||null,descricao:descricao.trim()||null,
  });
  setSalvando(false);
  if(error){onError(error.message);return}
  setClienteId('');setTipoId('');setResponsavelId(userId);setVencimento('');setDescricao('');
  onDone();
 }

 return <section className="d-card d-pad" style={{marginBottom:16}}>
  <div className="d-panelhead"><h2>Novo evento</h2></div>
  <form onSubmit={criar} className="d-refform">
   <select className="d-input" value={clienteId} onChange={ev=>setClienteId(ev.target.value)}>
    <option value="">Cliente</option>
    {clientes.map(c=><option key={c.id} value={c.id}>{c.nome}</option>)}
   </select>
   <select className="d-input" value={tipoId} onChange={ev=>setTipoId(ev.target.value)}>
    <option value="">Tipo de obrigação</option>
    {tipos.map(t=><option key={t.id} value={t.id}>{t.nome}</option>)}
   </select>
   <select className="d-input" value={responsavelId} onChange={ev=>setResponsavelId(ev.target.value)}>
    {pessoas.map(p=><option key={p.id} value={p.id}>{p.full_name}</option>)}
   </select>
   <input className="d-input" type="date" value={vencimento} onChange={ev=>setVencimento(ev.target.value)}/>
   <input className="d-input" type="text" maxLength={500} placeholder="Descrição (opcional)" value={descricao}
    onChange={ev=>setDescricao(ev.target.value)}/>
   <button className="d-btn" type="submit" disabled={salvando}>{salvando?'Salvando…':'Criar evento'}</button>
  </form>
 </section>;
}

function CriarLoteForm({db,carteiras,tipos,pessoas,userId,onDone,onError}:{
 db:SupabaseClient;carteiras:Ref[];tipos:Ref[];pessoas:Pessoa[];userId:string;
 onDone:()=>void;onError:(msg:string)=>void;
}){
 const [carteiraId,setCarteiraId]=useState('');
 const [tipoId,setTipoId]=useState('');
 const [responsavelId,setResponsavelId]=useState(userId);
 const [vencimento,setVencimento]=useState('');
 const [salvando,setSalvando]=useState(false);
 const [mensagem,setMensagem]=useState('');

 async function criar(ev:FormEvent){
  ev.preventDefault();
  setMensagem('');
  if(!carteiraId){onError('Escolha uma carteira.');return}
  if(!tipoId){onError('Escolha um tipo de obrigação.');return}
  onError('');
  setSalvando(true);
  const {data,error}=await db.rpc('criar_eventos_carteira',{
   p_carteira_id:carteiraId,p_tipo_obrigacao_id:tipoId,p_responsavel_id:responsavelId,
   p_vencimento:vencimento||null,
  });
  setSalvando(false);
  if(error){onError(error.message);return}
  setMensagem(`${(data||[]).length} evento(s) criado(s).`);
  onDone();
 }

 return <section className="d-card d-pad" style={{marginBottom:16}}>
  <div className="d-panelhead"><h2>Criar em lote (carteira)</h2></div>
  {mensagem&&<p className="d-note">{mensagem}</p>}
  <form onSubmit={criar} className="d-refform">
   <select className="d-input" value={carteiraId} onChange={ev=>setCarteiraId(ev.target.value)}>
    <option value="">Carteira</option>
    {carteiras.map(c=><option key={c.id} value={c.id}>{c.nome}</option>)}
   </select>
   <select className="d-input" value={tipoId} onChange={ev=>setTipoId(ev.target.value)}>
    <option value="">Tipo de obrigação</option>
    {tipos.map(t=><option key={t.id} value={t.id}>{t.nome}</option>)}
   </select>
   <select className="d-input" value={responsavelId} onChange={ev=>setResponsavelId(ev.target.value)}>
    {pessoas.map(p=><option key={p.id} value={p.id}>{p.full_name}</option>)}
   </select>
   <input className="d-input" type="date" value={vencimento} onChange={ev=>setVencimento(ev.target.value)}/>
   <button className="d-btn" type="submit" disabled={salvando}>{salvando?'Criando…':'Criar eventos'}</button>
  </form>
 </section>;
}

export function EventoDetalhe({evento,db,userId,clientes,tipos,pessoas,nomeCliente,nomeTipo,nomePessoa,confirm,onFechar,onSalvo,onError}:{
 evento:Evento;db:SupabaseClient;userId:string;clientes:Ref[];tipos:Ref[];pessoas:Pessoa[];
 nomeCliente:(id:string)=>string;nomeTipo:(id:string)=>string;nomePessoa:(id:string)=>string;
 confirm:(opts:{title:string;message:string;confirmLabel:string;danger?:boolean})=>Promise<boolean>;
 onFechar:()=>void;onSalvo:()=>void;onError:(msg:string)=>void;
}){
 const [status,setStatus]=useState<Status>(evento.status);
 const [responsavelId,setResponsavelId]=useState(evento.responsavel_id);
 const [vencimento,setVencimento]=useState(evento.vencimento||'');
 const [descricao,setDescricao]=useState(evento.descricao||'');
 const [salvando,setSalvando]=useState(false);
 const [registros,setRegistros]=useState<Apontamento[]>([]);
 const [rodando,setRodando]=useState<Apontamento|null>(null);
 const [now,setNow]=useState(Date.now());
 const [manualData,setManualData]=useState(iso(new Date()));
 const [manualHoras,setManualHoras]=useState('');
 const [manualDesc,setManualDesc]=useState('');
 const [ocupado,setOcupado]=useState(false);

 const carregarRegistros=useCallback(async()=>{
  const [regs,ativo]=await Promise.all([
   db.from('apontamentos').select('id,data,descricao,horas_gastas,hora_inicio,hora_fim,modo,status')
     .eq('evento_id',evento.id).order('data',{ascending:false}),
   db.from('apontamentos').select('id,data,descricao,hora_inicio,hora_fim,modo,status')
     .eq('profile_id',userId).eq('status','em_andamento').eq('evento_id',evento.id).maybeSingle(),
  ]);
  setRegistros((regs.data||[]) as Apontamento[]);
  setRodando((ativo.data||null) as Apontamento|null);
 },[db,evento.id,userId]);

 useEffect(()=>{void carregarRegistros()},[carregarRegistros]);
 useEffect(()=>{if(!rodando)return;const t=setInterval(()=>setNow(Date.now()),1000);return()=>clearInterval(t)},[rodando]);

 async function salvarCampos(){
  setSalvando(true);onError('');
  const {error}=await db.from('eventos').update({status,responsavel_id:responsavelId,vencimento:vencimento||null,descricao:descricao.trim()||null}).eq('id',evento.id);
  setSalvando(false);
  if(error){onError(error.message);return}
  onSalvo();
 }

 async function excluirEvento(){
  const ok=await confirm({title:'Excluir evento',message:'Excluir este evento e seu histórico de apontamentos? Apontamentos existentes impedem a exclusão.',confirmLabel:'Excluir',danger:true});
  if(!ok)return;
  onError('');
  const {error}=await db.from('eventos').delete().eq('id',evento.id);
  if(error){onError(`Não foi possível excluir: ${error.message}`);return}
  onSalvo();onFechar();
 }

 async function iniciarCronometro(){
  setOcupado(true);onError('');
  const {error}=await db.from('apontamentos').insert({
   profile_id:userId,evento_id:evento.id,data:iso(new Date()),
   modo:'ponto',status:'em_andamento',tipo:'evento',hora_inicio:new Date().toISOString(),
  });
  setOcupado(false);
  if(error){onError(error.message);return}
  await carregarRegistros();
 }

 async function pararCronometro(){
  if(!rodando)return;
  setOcupado(true);onError('');
  const {error}=await db.rpc('finalizar_apontamento',{apontamento_id:rodando.id});
  setOcupado(false);
  if(error){onError(error.message);return}
  await carregarRegistros();
 }

 async function lancarManual(ev:FormEvent){
  ev.preventDefault();
  const horas=Number(manualHoras.replace(',','.'));
  if(!horas||horas<=0){onError('Informe um número de horas válido.');return}
  onError('');setOcupado(true);
  const {error}=await db.from('apontamentos').insert({
   profile_id:userId,evento_id:evento.id,data:manualData,modo:'manual',
   horas_gastas:horas,descricao:manualDesc.trim()||null,
  });
  setOcupado(false);
  if(error){onError(error.message);return}
  setManualHoras('');setManualDesc('');
  await carregarRegistros();
 }

 const totalHoras=registros.filter(r=>r.status==='finalizado').reduce((s,r)=>s+Number(r.horas_gastas??0)*3600,0);
 const decorrido=rodando?Math.floor((now-new Date(rodando.hora_inicio!).getTime())/1000):0;

 return <div className="d-card d-pad" style={{marginBottom:8}}>
  <div className="d-panelhead">
   <h2>{nomeCliente(evento.cliente_id)} · {nomeTipo(evento.tipo_obrigacao_id)}</h2>
   <button className="d-btn ghost" onClick={onFechar}>Fechar</button>
  </div>

  <div className="d-refform">
   <select className="d-input" value={status} onChange={ev=>setStatus(ev.target.value as Status)}>
    {STATUS_LIST.map(s=><option key={s} value={s}>{STATUS_LABELS[s]}</option>)}
   </select>
   <select className="d-input" value={responsavelId} onChange={ev=>setResponsavelId(ev.target.value)}>
    {pessoas.map(p=><option key={p.id} value={p.id}>{p.full_name}</option>)}
   </select>
   <input className="d-input" type="date" value={vencimento} onChange={ev=>setVencimento(ev.target.value)}/>
   <input className="d-input" type="text" maxLength={500} placeholder="Descrição (opcional)" value={descricao}
    onChange={ev=>setDescricao(ev.target.value)}/>
   <button className="d-btn" disabled={salvando} onClick={()=>void salvarCampos()}>{salvando?'Salvando…':'Salvar'}</button>
   <button className="d-btn ghost" onClick={()=>void excluirEvento()}>Excluir evento</button>
  </div>

  <div className="d-panelhead" style={{marginTop:16}}>
   <h2>Horas</h2>
   <small>{clock(totalHoras)}</small>
  </div>

  {rodando
   ?<div className="d-line">
     <div><b>Cronômetro em andamento</b><small>{clock(decorrido)}</small></div>
     <button className="d-btn" disabled={ocupado} onClick={()=>void pararCronometro()}>Parar</button>
    </div>
   :<div className="d-line">
     <div><b>Nenhum cronômetro em andamento</b></div>
     <button className="d-btn" disabled={ocupado} onClick={()=>void iniciarCronometro()}>Iniciar cronômetro</button>
    </div>}

  <form onSubmit={lancarManual} className="d-refform" style={{marginTop:8}}>
   <input className="d-input" type="date" value={manualData} onChange={ev=>setManualData(ev.target.value)}/>
   <input className="d-input" type="text" inputMode="decimal" placeholder="Horas (ex: 1.5)" value={manualHoras}
    onChange={ev=>setManualHoras(ev.target.value)}/>
   <input className="d-input" type="text" placeholder="Descrição (opcional)" value={manualDesc}
    onChange={ev=>setManualDesc(ev.target.value)}/>
   <button className="d-btn" type="submit" disabled={ocupado}>Lançar manual</button>
  </form>

  {registros.length===0
   ?<p style={{color:'var(--muted)',fontSize:11,padding:'14px 0'}}>Nenhum apontamento ainda.</p>
   :registros.map(r=><div className="d-line" key={r.id}>
     <div>
      <b>{r.descricao?.trim()||'Sem descrição'}</b>
      <small>{new Date(r.data+'T00:00:00').toLocaleDateString('pt-BR')} · {r.status}</small>
     </div>
     <span className="d-duration">{clock(Number(r.horas_gastas??0)*3600)}</span>
    </div>)}
 </div>;
}
