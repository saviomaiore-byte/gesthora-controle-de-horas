import {useCallback,useEffect,useState} from 'react';
import type {FormEvent} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {useConfirm} from './DashboardLayout';

type Nota={id:string;evento_id:string|null;texto:string;fixada:boolean;updated_at:string};
type Ref={id:string;nome:string};
type Evento={id:string;cliente_id:string;tipo_obrigacao_id:string;vencimento:string|null};

function rotuloEvento(e:Evento,clientes:Ref[],tipos:Ref[]):string{
 const cliente=clientes.find(c=>c.id===e.cliente_id)?.nome||'—';
 const tipo=tipos.find(t=>t.id===e.tipo_obrigacao_id)?.nome||'—';
 const vencimento=e.vencimento?new Date(e.vencimento+'T00:00:00').toLocaleDateString('pt-BR'):'sem vencimento';
 return `${cliente} · ${tipo} · ${vencimento}`;
}

export function NotasContent({db,userId}:{db:SupabaseClient;userId:string}){
 const [notas,setNotas]=useState<Nota[]>([]);
 const [eventos,setEventos]=useState<Evento[]>([]);
 const [clientes,setClientes]=useState<Ref[]>([]);
 const [tipos,setTipos]=useState<Ref[]>([]);
 const [loading,setLoading]=useState(true);
 const [erro,setErro]=useState('');
 const [editandoId,setEditandoId]=useState('');
 const [textoEdit,setTextoEdit]=useState('');
 const {confirm,dialog}=useConfirm();

 const load=useCallback(async()=>{
  setLoading(true);
  const [n,ev,c,t]=await Promise.all([
   db.from('notas').select('id,evento_id,texto,fixada,updated_at')
     .order('fixada',{ascending:false}).order('updated_at',{ascending:false}),
   db.from('eventos').select('id,cliente_id,tipo_obrigacao_id,vencimento').order('vencimento',{ascending:true,nullsFirst:false}),
   db.from('clientes').select('id,nome').order('nome'),
   db.from('tipos_obrigacao').select('id,nome').order('nome'),
  ]);
  if(n.error){setErro(n.error.message)}else{setNotas((n.data||[]) as Nota[])}
  setEventos((ev.data||[]) as Evento[]);
  setClientes((c.data||[]) as Ref[]);
  setTipos((t.data||[]) as Ref[]);
  setLoading(false);
 },[db]);

 useEffect(()=>{void load()},[load]);

 const nomeEvento=(id:string|null)=>{
  if(!id)return'';
  const e=eventos.find(x=>x.id===id);
  return e?rotuloEvento(e,clientes,tipos):'';
 };

 async function fixar(nota:Nota){
  setErro('');
  const {error}=await db.from('notas').update({fixada:!nota.fixada}).eq('id',nota.id);
  if(error){setErro(error.message);return}
  await load();
 }

 function iniciarEdicao(nota:Nota){
  setEditandoId(nota.id);setTextoEdit(nota.texto);
 }

 async function salvarTexto(id:string){
  if(!textoEdit.trim()){setErro('Informe um texto.');return}
  setErro('');
  const {error}=await db.from('notas').update({texto:textoEdit.trim()}).eq('id',id);
  if(error){setErro(error.message);return}
  setEditandoId('');setTextoEdit('');
  await load();
 }

 async function excluir(id:string){
  const ok=await confirm({title:'Excluir nota',message:'Excluir esta nota?',confirmLabel:'Excluir',danger:true});
  if(!ok)return;
  setErro('');
  const {error}=await db.from('notas').delete().eq('id',id);
  if(error){setErro(error.message);return}
  await load();
 }

 return <>
  <CriarNotaForm db={db} eventos={eventos} clientes={clientes} tipos={tipos} onDone={()=>void load()} onError={setErro}/>

  {erro&&<p className="grid-notice" style={{borderRadius:6}}>{erro}</p>}

  <section className="d-card d-pad">
   <div className="d-panelhead">
    <h2>Suas notas</h2>
    <small>{loading?'CARREGANDO':`${notas.length}`}</small>
   </div>
   {loading
    ?<p style={{color:'var(--muted)',fontSize:11,padding:'14px 0'}}>Carregando…</p>
    :notas.length===0
    ?<p style={{color:'var(--muted)',fontSize:11,padding:'14px 0'}}>Nenhuma nota ainda.</p>
    :notas.map(nota=><div className="d-line" key={nota.id}>
      {editandoId===nota.id
       ?<>
         <textarea className="d-input" rows={3} value={textoEdit} autoFocus
          onChange={ev=>setTextoEdit(ev.target.value)}/>
         <div style={{display:'flex',gap:8}}>
          <button className="d-btn" onClick={()=>void salvarTexto(nota.id)}>Salvar</button>
          <button className="d-btn ghost" onClick={()=>{setEditandoId('');setTextoEdit('')}}>Cancelar</button>
         </div>
        </>
       :<>
         <div>
          <b style={{whiteSpace:'pre-wrap'}}>{nota.fixada?'📌 ':''}{nota.texto}</b>
          <small>{nomeEvento(nota.evento_id)||'Sem vínculo com evento'}</small>
         </div>
         <div style={{display:'flex',gap:8}}>
          <button className="d-btn ghost" onClick={()=>void fixar(nota)}>{nota.fixada?'Desafixar':'Fixar'}</button>
          <button className="d-btn ghost" onClick={()=>iniciarEdicao(nota)}>Editar</button>
          <button className="d-btn ghost" onClick={()=>void excluir(nota.id)}>Excluir</button>
         </div>
        </>}
     </div>)}
   {dialog}
  </section>
 </>;
}

function CriarNotaForm({db,eventos,clientes,tipos,onDone,onError}:{
 db:SupabaseClient;eventos:Evento[];clientes:Ref[];tipos:Ref[];
 onDone:()=>void;onError:(msg:string)=>void;
}){
 const [texto,setTexto]=useState('');
 const [eventoId,setEventoId]=useState('');
 const [salvando,setSalvando]=useState(false);

 async function criar(ev:FormEvent){
  ev.preventDefault();
  if(!texto.trim()){onError('Informe um texto.');return}
  onError('');
  setSalvando(true);
  const {error}=await db.from('notas').insert({texto:texto.trim(),evento_id:eventoId||null});
  setSalvando(false);
  if(error){onError(error.message);return}
  setTexto('');setEventoId('');
  onDone();
 }

 return <section className="d-card d-pad" style={{marginBottom:16}}>
  <div className="d-panelhead"><h2>Nova nota</h2></div>
  <form onSubmit={criar} className="d-refform">
   <textarea className="d-input" rows={2} placeholder="Escreva sua nota" value={texto}
    onChange={ev=>setTexto(ev.target.value)}/>
   <select className="d-input" value={eventoId} onChange={ev=>setEventoId(ev.target.value)}>
    <option value="">Sem vínculo com evento</option>
    {eventos.map(e=><option key={e.id} value={e.id}>{rotuloEvento(e,clientes,tipos)}</option>)}
   </select>
   <button className="d-btn" type="submit" disabled={salvando}>{salvando?'Salvando…':'Criar nota'}</button>
  </form>
 </section>;
}
