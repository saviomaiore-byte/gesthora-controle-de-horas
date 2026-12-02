import {useCallback,useEffect,useMemo,useState} from 'react';
import type {FormEvent} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {Link} from 'react-router-dom';
import {useConfirm} from './DashboardLayout';

export type Status='pendente'|'em_andamento'|'concluido';
export type Projeto={
 id:string;nome:string;descricao:string|null;status:Status;
 data_inicio:string|null;data_fim:string|null;cover_key:string|null;
 archived_at:string|null;updated_at:string|null;
 empresa_id:string|null;cliente_id:string|null;
 empresas:{nome:string}|null;clientes:{nome:string}|null;
};
type Ref={id:string;nome:string};

/* clientes!cliente_id desambigua o embed: desde projeto_clientes (N:N), o
   PostgREST enxerga dois caminhos entre projetos e clientes e recusa a
   consulta sem indicar qual FK usar — este é o campo legado direto. */
const SELECT='id,nome,descricao,status,data_inicio,data_fim,cover_key,archived_at,updated_at,empresa_id,cliente_id,empresas(nome),clientes!cliente_id(nome)';
export const STATUS_LABEL:Record<Status,string>={pendente:'Pendente',em_andamento:'Em andamento',concluido:'Concluído'};
const VIEW_KEY='hc.projetos.view';
const TIPOS=['image/jpeg','image/png','image/webp'];
const LIMITE=5*1024*1024;

const clock=(s:number)=>`${String(Math.floor(s/3600)).padStart(2,'0')}:${String(Math.floor(s/60)%60).padStart(2,'0')}`;
const iniciais=(nome:string)=>nome.trim().split(/\s+/).slice(0,2).map(p=>p[0]||'').join('').toLocaleUpperCase('pt-BR');

export function ProjectsContent({db,userId}:{db:SupabaseClient;userId:string}){
 const [itens,setItens]=useState<Projeto[]>([]);
 const [horas,setHoras]=useState<Record<string,number>>({});
 const [capas,setCapas]=useState<Record<string,string>>({});
 const [empresas,setEmpresas]=useState<Ref[]>([]);
 const [loading,setLoading]=useState(true);
 const [erro,setErro]=useState('');

 const [busca,setBusca]=useState('');
 const [filtro,setFiltro]=useState<'todos'|Status>('todos');
 const [ordem,setOrdem]=useState<'updated_at'|'nome'|'horas'>('updated_at');
 /* localStorage pode lançar em janela privada; a preferência é conveniência. */
 const [view,setView]=useState<'grade'|'lista'>(()=>{
  try{return localStorage.getItem(VIEW_KEY)==='lista'?'lista':'grade'}catch{return 'grade'}
 });
 useEffect(()=>{try{localStorage.setItem(VIEW_KEY,view)}catch{/* preferência é opcional */}},[view]);

 const [form,setForm]=useState<Projeto|'novo'|null>(null);
 const {confirm,dialog}=useConfirm();

 const load=useCallback(async()=>{
  setLoading(true);
  const [p,e]=await Promise.all([
   db.from('projetos').select(SELECT).is('archived_at',null).order('updated_at',{ascending:false}),
   db.from('empresas').select('id,nome').eq('ativo',true).order('nome'),
  ]);
  setErro(p.error?p.error.message:'');
  const lista=(p.error?[]:(p.data||[])) as unknown as Projeto[];
  setItens(lista);
  setEmpresas((e.data||[]) as Ref[]);

  /* Totais num agrupamento só, não uma consulta por card. */
  if(lista.length){
   const {data}=await db.from('apontamentos')
    .select('projeto_id,horas_gastas')
    .eq('profile_id',userId).eq('status','finalizado')
    .in('projeto_id',lista.map(item=>item.id));
   const soma:Record<string,number>={};
   for(const r of (data||[]) as {projeto_id:string;horas_gastas:number|null}[]){
    soma[r.projeto_id]=(soma[r.projeto_id]||0)+Number(r.horas_gastas??0)*3600;
   }
   setHoras(soma);
  }else setHoras({});
  setLoading(false);
 },[db,userId]);

 useEffect(()=>{void load()},[load]);

 /* Capa é privada: o banco guarda a chave, a URL é assinada. Um lote só
    (createSignedUrls) em vez de uma chamada por card — numa grade com muitos
    projetos isso era uma viagem de rede por capa antes de qualquer imagem
    começar a baixar. Validade de 1h: a grade reaparece bastante ao navegar
    entre telas, então 300s expirava rápido demais e forçava reassinar toda hora. */
 useEffect(()=>{
  const faltando=itens.filter(p=>p.cover_key&&!capas[p.id]);
  if(!faltando.length)return;
  let live=true;
  void db.storage.from('project-covers')
   .createSignedUrls(faltando.map(p=>p.cover_key as string),3600)
   .then(({data})=>{
    if(!live||!data)return;
    const porChave=new Map(data.map(d=>[d.path,d.signedUrl]));
    const pares=faltando.map(p=>[p.id,porChave.get(p.cover_key as string)||''] as const);
    setCapas(atual=>({...atual,...Object.fromEntries(pares.filter(([,u])=>u))}));
   });
  return()=>{live=false};
 },[itens,capas,db]);

 async function arquivar(p:Projeto){
  if(!await confirm({title:'Arquivar projeto',message:`Arquivar "${p.nome}"? Ele sai do catálogo, mas os registros permanecem.`,confirmLabel:'Arquivar'}))return;
  const {error}=await db.from('projetos').update({archived_at:new Date().toISOString()}).eq('id',p.id);
  if(error){setErro(error.message);return}
  await load();
 }

 async function mudarStatus(p:Projeto,status:Status){
  const {error}=await db.from('projetos').update({status}).eq('id',p.id);
  if(error){setErro(error.message);return}
  await load();
 }

 const visiveis=useMemo(()=>{
  const termo=busca.trim().toLocaleLowerCase('pt-BR');
  return itens
   .filter(p=>filtro==='todos'||p.status===filtro)
   .filter(p=>!termo||p.nome.toLocaleLowerCase('pt-BR').includes(termo))
   .sort((a,b)=>{
    if(ordem==='nome')return a.nome.localeCompare(b.nome,'pt-BR');
    if(ordem==='horas')return (horas[b.id]||0)-(horas[a.id]||0);
    return (b.updated_at||'').localeCompare(a.updated_at||'');
   });
 },[itens,busca,filtro,ordem,horas]);

 if(form) return <ProjectForm db={db} userId={userId} projeto={form==='novo'?null:form}
  empresas={empresas}
  onClose={()=>setForm(null)} onSaved={async()=>{setForm(null);await load()}}/>;

 return <>
  <div className="d-projtools">
   <input className="d-input" type="search" value={busca} placeholder="Buscar por nome" aria-label="Buscar projetos por nome"
    onChange={ev=>setBusca(ev.target.value)}/>
   <select className="d-input" value={filtro} aria-label="Filtrar projetos por status" onChange={ev=>setFiltro(ev.target.value as 'todos'|Status)}>
    <option value="todos">Todos os status</option>
    {(Object.keys(STATUS_LABEL) as Status[]).map(s=><option key={s} value={s}>{STATUS_LABEL[s]}</option>)}
   </select>
   <select className="d-input" value={ordem} aria-label="Ordenar projetos" onChange={ev=>setOrdem(ev.target.value as 'updated_at'|'nome'|'horas')}>
    <option value="updated_at">Mais recentes</option>
    <option value="nome">Nome</option>
    <option value="horas">Horas</option>
   </select>
   <div className="d-viewtoggle" role="group" aria-label="Visualização">
    <button className={`d-btn${view==='grade'?'':' ghost'}`} aria-pressed={view==='grade'} onClick={()=>setView('grade')}>Grade</button>
    <button className={`d-btn${view==='lista'?'':' ghost'}`} aria-pressed={view==='lista'} onClick={()=>setView('lista')}>Lista</button>
   </div>
   <button className="d-btn" onClick={()=>setForm('novo')}>+ Novo projeto</button>
  </div>

  {erro&&<p className="grid-notice" style={{borderRadius:6}}>{erro}</p>}

  {loading
   ?<p style={{color:'var(--muted)',fontSize:11,padding:'24px 0'}}>Carregando seus projetos…</p>
   :itens.length===0
   ?<section className="d-card d-pad">
     <div className="d-panelhead"><h2>Nenhum projeto ainda</h2></div>
     <p style={{color:'var(--muted)',fontSize:11,lineHeight:1.6}}>Crie um projeto para agrupar seu tempo por trabalho. Só você enxerga os seus projetos.</p>
    </section>
   :visiveis.length===0
   ?<section className="d-card d-pad"><p style={{color:'var(--muted)',fontSize:11}}>Nenhum projeto corresponde ao filtro.</p></section>
   :view==='grade'
   ?<div className="d-projgrid">
     {visiveis.map(p=><article className="d-card d-projcard" key={p.id}>
      <Link to={`/projetos/${p.id}`} className="d-projcover" aria-label={`Abrir ${p.nome}`}>
       {capas[p.id]
        ?<img src={capas[p.id]} alt="" width={400} height={174} loading="lazy" decoding="async"/>
        :<span className="d-projinit" aria-hidden="true">{iniciais(p.nome)}</span>}
      </Link>
      <div className="d-projbody">
       <div className="d-projmeta">
        <span className={`d-projstatus d-st-${p.status}`}>{STATUS_LABEL[p.status]}</span>
        <ProjectActions projeto={p} onEdit={()=>setForm(p)} onStatus={mudarStatus} onArchive={arquivar} compact/>
       </div>
       <Link to={`/projetos/${p.id}`} className="d-projname">{p.nome}</Link>
       <small>{[p.empresas?.nome,p.clientes?.nome].filter(Boolean).join(' · ')||'Sem empresa ou cliente'}</small>
       <div className="d-projsummary">
        <div className="d-projtotal">
         <span>Tempo total</span>
         <strong>{String(Math.floor((horas[p.id]||0)/3600)).padStart(2,'0')}<small>h</small> {String(Math.floor((horas[p.id]||0)/60)%60).padStart(2,'0')}<small>min</small></strong>
        </div>
        <Link to={`/projetos/${p.id}`} className="d-projopen">Abrir projeto <span aria-hidden="true">↗</span></Link>
       </div>
      </div>
     </article>)}
    </div>
   :<section className="d-projlist" aria-label="Projetos em lista">
     {visiveis.map(p=><article className="d-card d-projrow" key={p.id}>
      <Link to={`/projetos/${p.id}`} className="d-projthumb" aria-label={`Abrir ${p.nome}`}>
       {capas[p.id]?<img src={capas[p.id]} alt="" width={70} height={54} loading="lazy" decoding="async"/>:<span aria-hidden="true">{iniciais(p.nome)}</span>}
      </Link>
      <div className="d-projrowinfo">
       <Link to={`/projetos/${p.id}`} className="d-projname">{p.nome}</Link>
       <small>{[p.empresas?.nome,p.clientes?.nome].filter(Boolean).join(' · ')||'Sem empresa ou cliente'}</small>
      </div>
      <span className={`d-projstatus d-st-${p.status}`}>{STATUS_LABEL[p.status]}</span>
      <span className="d-projrowtime"><small>Tempo total</small><strong>{clock(horas[p.id]||0)}</strong></span>
      <Link to={`/projetos/${p.id}`} className="d-projopen">Abrir projeto <span aria-hidden="true">↗</span></Link>
      <ProjectActions projeto={p} onEdit={()=>setForm(p)} onStatus={mudarStatus} onArchive={arquivar} compact/>
     </article>)}
    </section>
  }
  <p className="d-note">Cada conta enxerga apenas os próprios projetos. Arquivar preserva os registros já lançados.</p>
  {dialog}
 </>;
}

function ProjectActions({projeto,onEdit,onStatus,onArchive,compact=false}:{
 projeto:Projeto;onEdit:()=>void;
 onStatus:(p:Projeto,s:Status)=>Promise<void>;onArchive:(p:Projeto)=>Promise<void>;
 compact?:boolean;
}){
 if(!compact)return <span className="d-projactions">
  <button className="d-btn ghost" onClick={onEdit}>Editar</button>
  {projeto.status==='concluido'
   ?<button className="d-btn ghost" onClick={()=>void onStatus(projeto,'em_andamento')}>Reabrir</button>
   :<button className="d-btn ghost" onClick={()=>void onStatus(projeto,'concluido')}>Concluir</button>}
  <button className="d-btn ghost" onClick={()=>void onArchive(projeto)}>Arquivar</button>
 </span>;

 return <details className="d-projactions"
  onBlur={ev=>{if(!ev.currentTarget.contains(ev.relatedTarget as Node|null))ev.currentTarget.open=false}}
  onKeyDown={ev=>{if(ev.key==='Escape')ev.currentTarget.open=false}}>
  <summary aria-label={`Ações de ${projeto.nome}`} title="Ações do projeto">···</summary>
  <span className="d-projmenu">
   <button type="button" onClick={onEdit}>Editar projeto</button>
   {projeto.status==='concluido'
    ?<button type="button" onClick={ev=>{ev.currentTarget.closest('details')?.removeAttribute('open');void onStatus(projeto,'em_andamento')}}>Reabrir projeto</button>
    :<button type="button" onClick={ev=>{ev.currentTarget.closest('details')?.removeAttribute('open');void onStatus(projeto,'concluido')}}>Concluir projeto</button>}
   <button type="button" onClick={ev=>{ev.currentTarget.closest('details')?.removeAttribute('open');void onArchive(projeto)}}>Arquivar projeto</button>
  </span>
 </details>;
}

export function ProjectForm({db,userId,projeto,empresas,onClose,onSaved}:{
 db:SupabaseClient;userId:string;projeto:Projeto|null;
 empresas:Ref[];onClose:()=>void;onSaved:()=>Promise<void>;
}){
 const [nome,setNome]=useState(projeto?.nome||'');
 const [descricao,setDescricao]=useState(projeto?.descricao||'');
 const [status,setStatus]=useState<Status>(projeto?.status||'pendente');
 const [empresa,setEmpresa]=useState(projeto?.empresa_id||'');
 const [inicio,setInicio]=useState(projeto?.data_inicio||'');
 const [fim,setFim]=useState(projeto?.data_fim||'');
 const [arquivo,setArquivo]=useState<File|null>(null);
 const [previa,setPrevia]=useState('');
 const [removerCapa,setRemoverCapa]=useState(false);
 const [erro,setErro]=useState('');
 const [aviso,setAviso]=useState('');
 const [salvando,setSalvando]=useState(false);

 useEffect(()=>{
  if(!arquivo){setPrevia('');return}
  const url=URL.createObjectURL(arquivo);
  setPrevia(url);
  return()=>URL.revokeObjectURL(url);
 },[arquivo]);

 function escolher(file:File|null){
  setErro('');
  if(!file){setArquivo(null);return}
  if(!TIPOS.includes(file.type)){setErro('A capa precisa ser JPG, PNG ou WebP.');return}
  if(file.size>LIMITE){setErro('A capa precisa ter no máximo 5 MB.');return}
  setArquivo(file);setRemoverCapa(false);
 }

 /* A capa é enviada depois de o projeto existir, porque a chave do objeto
    inclui o id. Falha no envio não pode descartar o projeto já salvo. */
 async function enviarCapa(projetoId:string){
  const ext=arquivo!.type==='image/png'?'png':arquivo!.type==='image/webp'?'webp':'jpg';
  const key=`${userId}/${projetoId}/capa-${Date.now()}.${ext}`;
  const up=await db.storage.from('project-covers').upload(key,arquivo!,{contentType:arquivo!.type,upsert:true});
  if(up.error)return {key:'',erro:up.error.message};
  return {key,erro:''};
 }

 async function salvar(ev:FormEvent){
  ev.preventDefault();
  const limpo=nome.trim();
  if(!limpo){setErro('O nome do projeto é obrigatório.');return}
  if(limpo.length>160){setErro('O nome pode ter até 160 caracteres.');return}
  if(inicio&&fim&&fim<inicio){setErro('A data de fim não pode ser anterior à de início.');return}
  setErro('');setAviso('');setSalvando(true);

  const campos={
   nome:limpo,
   descricao:descricao.trim()||null,
   status,
   empresa_id:empresa||null,
   data_inicio:inicio||null,
   data_fim:fim||null,
  };

  let id=projeto?.id||'';
  if(projeto){
   const {error}=await db.from('projetos').update(campos).eq('id',projeto.id);
   if(error){setSalvando(false);setErro(error.message);return}
  }else{
   /* created_by tem default auth.uid() e é imutável pela policy. */
   const {data,error}=await db.from('projetos').insert(campos).select('id').single();
   if(error){setSalvando(false);setErro(error.message);return}
   id=data.id;
  }

  const anterior=projeto?.cover_key||'';
  if(arquivo){
   const {key,erro:falha}=await enviarCapa(id);
   if(falha){
    setSalvando(false);
    setAviso(`Projeto salvo, mas a capa não subiu: ${falha}. Tente enviar novamente pela edição.`);
    return;
   }
   await db.from('projetos').update({cover_key:key}).eq('id',id);
   /* Só apaga a anterior depois que a nova referência está salva. */
   if(anterior&&anterior!==key)await db.storage.from('project-covers').remove([anterior]);
  }else if(removerCapa&&anterior){
   await db.from('projetos').update({cover_key:null}).eq('id',id);
   await db.storage.from('project-covers').remove([anterior]);
  }

  setSalvando(false);
  await onSaved();
 }

 return <form className="d-card d-pad d-projform" onSubmit={salvar}>
  <div className="d-panelhead">
   <h2>{projeto?'Editar projeto':'Novo projeto'}</h2>
   <button className="d-btn ghost" type="button" onClick={onClose}>Cancelar</button>
  </div>

  <div className="d-projfields">
   <label className="d-projwide">Nome
    <input className="d-input" type="text" maxLength={160} value={nome} autoFocus
     placeholder="Como você chama este trabalho?" onChange={ev=>setNome(ev.target.value)}/>
   </label>
   <label>Status
    <select className="d-input" value={status} onChange={ev=>setStatus(ev.target.value as Status)}>
     {(Object.keys(STATUS_LABEL) as Status[]).map(s=><option key={s} value={s}>{STATUS_LABEL[s]}</option>)}
    </select>
   </label>
   <label>Empresa
    <select className="d-input" value={empresa} onChange={ev=>setEmpresa(ev.target.value)}>
     <option value="">Sem empresa</option>
     {empresas.map(e=><option key={e.id} value={e.id}>{e.nome}</option>)}
    </select>
   </label>
   <label>Início
    <input className="d-input" type="date" value={inicio} onChange={ev=>setInicio(ev.target.value)}/>
   </label>
   <label>Fim
    <input className="d-input" type="date" value={fim} min={inicio||undefined} onChange={ev=>setFim(ev.target.value)}/>
   </label>
   <label className="d-projwide">Descrição
    <textarea className="d-input" rows={3} maxLength={2000} value={descricao}
     placeholder="Opcional" onChange={ev=>setDescricao(ev.target.value)}/>
   </label>
   <label className="d-projwide"><span>Capa <i style={{color:'var(--muted)',fontStyle:'normal'}}>· JPG, PNG ou WebP, até 5 MB</i></span>
    <input className="d-input" type="file" accept={TIPOS.join(',')}
     onChange={ev=>escolher(ev.target.files?.[0]||null)}/>
   </label>
   {previa&&<div className="d-projwide d-projpreview"><img src={previa} alt="Prévia da capa"/></div>}
   {projeto?.cover_key&&!arquivo&&<label className="d-projwide" style={{display:'flex',gap:8,alignItems:'center'}}>
    <input type="checkbox" checked={removerCapa} onChange={ev=>setRemoverCapa(ev.target.checked)}/>
    Remover a capa atual
   </label>}
  </div>

  <p className="d-note">{projeto
   ?'Clientes deste projeto se gerenciam na página dele, em "Clientes" — você pode ter nenhum, um ou vários.'
   :'Depois de salvar, adicione clientes na página do projeto — nenhum, um ou vários.'}</p>

  {erro&&<p className="grid-notice" style={{borderRadius:6}}>{erro}</p>}
  {aviso&&<p className="grid-notice" style={{borderRadius:6}}>{aviso}</p>}

  <div style={{display:'flex',gap:8,marginTop:12}}>
   <button className="d-btn" type="submit" disabled={salvando}>{salvando?'Salvando…':'Salvar projeto'}</button>
   <button className="d-btn ghost" type="button" onClick={onClose}>Cancelar</button>
  </div>
 </form>;
}
