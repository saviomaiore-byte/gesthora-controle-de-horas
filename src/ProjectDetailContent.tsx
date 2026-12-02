import {useCallback,useEffect,useState} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {Link} from 'react-router-dom';
import {onTimerChanged} from './timerBus';
import {useConfirm} from './DashboardLayout';
import {ProjectForm,type Projeto,type Status,STATUS_LABEL} from './ProjectsContent';
import {RecordsContent} from './RecordsContent';
import {activateProject,deactivateProject,newDocumentId,scopeBridgeAvailable,
        type ProjectScope} from './projectScope';

type Ref={id:string;nome:string};
type PastaCliente={id:string;nome:string;totalSegundos:number;legado:boolean};

const clock=(s:number)=>[Math.floor(s/3600),Math.floor(s/60)%60,Math.floor(s)%60]
 .map(n=>String(n).padStart(2,'0')).join(':');
const diaBR=(d:string)=>d.split('-').reverse().join('/');

/* Página do projeto: capa e ações do projeto, pastas de clientes e, abaixo, a
   mesma tela de Registros (cards, cronômetro, filtros, lista e edição) filtrada
   por este projeto — um só componente, para as duas telas não divergirem. */
export function ProjectDetailContent({db,userId,projetoId}:{db:SupabaseClient;userId:string;projetoId:string}){
 const [projeto,setProjeto]=useState<Projeto|null>(null);
 const [capa,setCapa]=useState('');
 const [totalGeral,setTotalGeral]=useState(0);
 const [empresas,setEmpresas]=useState<Ref[]>([]);
 const [clientes,setClientes]=useState<Ref[]>([]);
 const [clientesProjeto,setClientesProjeto]=useState<{id:string;nome:string;totalSegundos:number}[]>([]);
 const [novoClienteId,setNovoClienteId]=useState('');
 const [adicionando,setAdicionando]=useState(false);
 const [loading,setLoading]=useState(true);
 const [erro,setErro]=useState('');
 const [editando,setEditando]=useState(false);
 const [escopo,setEscopo]=useState<ProjectScope|null>(null);
 const {confirm,dialog}=useConfirm();

 const load=useCallback(async()=>{
  setLoading(true);
  const [p,geral,e,c,vinc,totais]=await Promise.all([
   /* clientes!cliente_id desambigua o embed: desde projeto_clientes (N:N),
      o PostgREST enxerga dois caminhos entre projetos e clientes e recusa
      a consulta sem indicar qual FK usar — este é o campo legado direto. */
   db.from('projetos').select('id,nome,descricao,status,data_inicio,data_fim,cover_key,archived_at,updated_at,empresa_id,cliente_id,empresas(nome),clientes!cliente_id(nome)').eq('id',projetoId).maybeSingle(),
   /* Total do histórico inteiro: com cliente único (legado), é o total da pasta dele. */
   db.from('apontamentos').select('horas_gastas')
     .eq('profile_id',userId).eq('projeto_id',projetoId).eq('status','finalizado'),
   db.from('empresas').select('id,nome').eq('ativo',true).order('nome'),
   db.from('clientes').select('id,nome').order('nome'),
   db.from('projeto_clientes').select('cliente_id,clientes(nome)').eq('projeto_id',projetoId),
   db.from('vw_horas_por_cliente_em_projeto').select('cliente_id,total_horas').eq('projeto_id',projetoId),
  ]);
  setErro(p.error?p.error.message:'');
  setProjeto((p.data||null) as unknown as Projeto|null);
  setTotalGeral(((geral.data||[]) as {horas_gastas:number|null}[])
   .reduce((s,r)=>s+Number(r.horas_gastas??0)*3600,0));
  setEmpresas((e.data||[]) as Ref[]);
  setClientes((c.data||[]) as Ref[]);
  const totaisPorCliente=new Map(((totais.data||[]) as {cliente_id:string;total_horas:number|null}[])
   .map(t=>[t.cliente_id,Number(t.total_horas??0)*3600]));
  setClientesProjeto(((vinc.data||[]) as unknown as {cliente_id:string;clientes:{nome:string}|null}[])
   .map(v=>({id:v.cliente_id,nome:v.clientes?.nome||'',totalSegundos:totaisPorCliente.get(v.cliente_id)||0})));
  setLoading(false);
 },[db,userId,projetoId]);

 useEffect(()=>{void load()},[load]);

 /* Parar o cronômetro muda as horas das pastas de clientes. */
 useEffect(()=>onTimerChanged(()=>void load()),[load]);

 useEffect(()=>{
  const chave=projeto?.cover_key;
  if(!chave){setCapa('');return}
  let live=true;
  void db.storage.from('project-covers').createSignedUrl(chave,3600)
   .then(({data})=>{if(live)setCapa(data?.signedUrl||'')});
  return()=>{live=false};
 },[projeto?.cover_key,db]);

 const concluido=projeto?.status==='concluido';

 /* Vínculo automático: ativa ao abrir a página do projeto e encerra ao sair.
    Só reagimos à rota — sair do foco para outro programa é permitido, então
    nada de desativar em blur ou visibilitychange. */
 useEffect(()=>{
  // O estado inicial ainda não carregou o projeto. Ativar antes do SELECT
  // criava sessões breves até em projetos concluídos e bloqueava o lote V2.
  if(!scopeBridgeAvailable||!projeto||projeto.status!=='em_andamento'||!!projeto.archived_at)return;
  let vivo=true;
  const documento=newDocumentId();
  let sessao='';
  void activateProject(projetoId,documento).then(estado=>{
   if(!vivo){
    /* A página já saiu antes do ACK: encerra a sessão que acabou de abrir,
       senão ela ficaria viva até expirar por falta de renovação. */
    if(estado.sessionId)void deactivateProject(estado.sessionId);
    return;
   }
   setEscopo(estado);
   sessao=estado.sessionId||'';
  });
  return()=>{
   vivo=false;
   setEscopo(null);
   if(sessao)void deactivateProject(sessao);
  };
 },[projetoId,projeto?.status,projeto?.archived_at]);

 async function mudarStatus(status:Status){
  const {error}=await db.from('projetos').update({status}).eq('id',projetoId);
  if(error){setErro(error.message);return}
  await load();
 }

 /* Projeto com cliente legado (campo direto) e sem nenhum vínculo N:N ainda:
    o trigger de exclusividade recusaria o insert com o campo preenchido, então
    primeiro migramos o legado para a tabela nova — preservando a pasta dele —
    e só então inserimos o novo cliente ao lado. */
 async function adicionarCliente(){
  if(!novoClienteId)return;
  setErro('');
  if(projeto?.cliente_id){
   const legadoId=projeto.cliente_id;
   const limpar=await db.from('projetos').update({cliente_id:null}).eq('id',projetoId);
   if(limpar.error){setErro(limpar.error.message);return}
   const {error}=await db.from('projeto_clientes')
    .insert([{projeto_id:projetoId,cliente_id:legadoId},{projeto_id:projetoId,cliente_id:novoClienteId}]);
   if(error){setErro(error.message);return}
  }else{
   const {error}=await db.from('projeto_clientes').insert({projeto_id:projetoId,cliente_id:novoClienteId});
   if(error){setErro(error.message);return}
  }
  setNovoClienteId('');setAdicionando(false);
  await load();
 }

 async function removerCliente(c:PastaCliente){
  if(!await confirm({title:'Remover cliente do projeto',
   message:`Remover a pasta de "${c.nome}"? O histórico de horas já registrado para este cliente é mantido; só a pasta deixa de aparecer aqui.`,
   confirmLabel:'Remover',danger:true}))return;
  setErro('');
  const {error}=await db.from('projeto_clientes').delete().eq('projeto_id',projetoId).eq('cliente_id',c.id);
  if(error){setErro(error.message);return}
  await load();
 }

 if(loading&&!projeto) return <p style={{color:'var(--muted)',fontSize:11,padding:'24px 0'}}>Carregando projeto…</p>;
 if(!projeto) return <section className="d-card d-pad">
  <div className="d-panelhead"><h2>Projeto não encontrado</h2></div>
  <p style={{color:'var(--muted)',fontSize:11}}>Ele pode ter sido arquivado, ou não pertence à sua conta.</p>
  <Link to="/projetos" className="d-btn" style={{marginTop:12,display:'inline-block'}}>Voltar para projetos</Link>
 </section>;

 if(editando) return <ProjectForm db={db} userId={userId} projeto={projeto}
  empresas={empresas}
  onClose={()=>setEditando(false)} onSaved={async()=>{setEditando(false);await load()}}/>;

 /* Cliente único (campo legado) também vira pasta: o que importa para quem usa
    é ver cada cliente do projeto, não como ele foi vinculado. */
 const pastas:PastaCliente[]=projeto.cliente_id
  ?[{id:projeto.cliente_id,nome:projeto.clientes?.nome||'Cliente',totalSegundos:totalGeral,legado:true}]
  :clientesProjeto.map(c=>({...c,legado:false}));
 /* Adicionar é sempre permitido: com cliente legado, adicionarCliente migra
    o legado para a tabela nova antes de inserir o novo, então não há mais
    "ou um, ou vários" do ponto de vista de quem usa. */
 const podeAdicionar=!concluido;
 const disponiveis=clientes.filter(c=>c.id!==projeto.cliente_id&&!clientesProjeto.some(cp=>cp.id===c.id));

 const topo=<>
  <section className="d-card d-projhead">
   <div className="d-projheadcover">
    {capa?<img src={capa} alt="" width={240} height={150} decoding="async"/>:<span className="d-projinit" aria-hidden="true">{projeto.nome.slice(0,2).toLocaleUpperCase('pt-BR')}</span>}
   </div>
   <div className="d-projheadbody">
    <div className="d-panelhead" style={{marginBottom:6}}>
     <h2>{projeto.nome}</h2>
     <span className={`d-tag d-st-${projeto.status}`}>{STATUS_LABEL[projeto.status]}</span>
    </div>
    <small style={{color:'var(--muted)',fontSize:9,display:'block'}}>
     {[projeto.empresas?.nome,projeto.clientes?.nome].filter(Boolean).join(' · ')||'Sem empresa ou cliente'}
     {projeto.data_inicio?` · início ${diaBR(projeto.data_inicio)}`:''}
     {projeto.data_fim?` · fim ${diaBR(projeto.data_fim)}`:''}
    </small>
    {projeto.descricao&&<p style={{color:'var(--muted)',fontSize:10,lineHeight:1.6,margin:'8px 0 0'}}>{projeto.descricao}</p>}
    <div className="d-projactions" style={{marginTop:12}}>
     <Link to="/projetos" className="d-btn ghost">← Projetos</Link>
     <button className="d-btn ghost" onClick={()=>setEditando(true)}>Editar</button>
     {podeAdicionar&&!adicionando&&<button className="d-btn ghost" onClick={()=>setAdicionando(true)}>+ Cliente</button>}
     {concluido
      ?<button className="d-btn ghost" onClick={()=>void mudarStatus('em_andamento')}>Reabrir projeto</button>
      :<button className="d-btn ghost" onClick={()=>void mudarStatus('concluido')}>Concluir</button>}
    </div>
    {podeAdicionar&&adicionando&&<div className="pf-addcli">
     <select className="d-input" autoFocus value={novoClienteId} onChange={ev=>setNovoClienteId(ev.target.value)} aria-label="Cliente">
      <option value="">Escolha um cliente…</option>
      {disponiveis.map(c=><option key={c.id} value={c.id}>{c.nome}</option>)}
     </select>
     <button className="d-btn" disabled={!novoClienteId} onClick={()=>void adicionarCliente()}>Adicionar</button>
     <button className="d-btn ghost" onClick={()=>{setAdicionando(false);setNovoClienteId('')}}>Cancelar</button>
    </div>}
   </div>
  </section>

  {escopo?.state==='active'&&escopo.projectId===projetoId&&
   <p className="d-scopebar" role="status">
    <i aria-hidden="true"/> Novas atividades estão sendo registradas neste projeto.
    <small>Enquanto esta página estiver aberta. Trabalhar em outros programas continua contando.</small>
   </p>}
  {escopo&&escopo.state!=='active'&&escopo.state!=='inactive'&&
   <p className="d-scopebar off" role="status">
    <i aria-hidden="true"/> Vínculo automático indisponível.
    <small>{escopo.error||'Instale e autorize a extensão GestHora para registrar automaticamente.'}</small>
   </p>}

  {erro&&<p className="grid-notice" style={{borderRadius:6}}>{erro}</p>}
 </>;

 /* Sem cliente no projeto, a seção não aparece: adicionar fica em "+ Cliente". */
 const meio=pastas.length>0&&<section className="pf-clients">
  <div className="pf-clients-head">
   <h2>Clientes <small>{pastas.length} {pastas.length===1?'pasta':'pastas'}</small></h2>
  </div>
  <div className="pf-grid">
   {pastas.map(c=>{
    const parte=totalGeral>0?Math.min(100,c.totalSegundos/totalGeral*100):0;
    return <div key={c.id} className="pf-folder">
     <Link to={`/projetos/${projetoId}/clientes/${c.id}`} className="pf-link">
      <span className="pf-icon" aria-hidden="true">
       <svg viewBox="0 0 24 24"><path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V7z"/></svg>
      </span>
      <span className="pf-body">
       <b title={c.nome}>{c.nome}</b>
       <span className="pf-hours">{clock(c.totalSegundos)}</span>
       <span className="pf-bar" title={`${Math.round(parte)}% das horas do projeto`}><i style={{width:`${parte}%`}}/></span>
       <small>{Math.round(parte)}% do projeto · Abrir pasta →</small>
      </span>
     </Link>
     {!c.legado&&!concluido&&<button type="button" className="pf-remove" onClick={()=>void removerCliente(c)} title="Remover cliente do projeto" aria-label={`Remover ${c.nome}`}>
      <svg viewBox="0 0 24 24"><path d="M6 6l12 12M18 6 6 18"/></svg>
     </button>}
    </div>;
   })}
  </div>
 </section>;

 return <div className="d-projdetail">
  <RecordsContent db={db} userId={userId} topo={topo} meio={meio||null}
   projeto={{id:projeto.id,nome:projeto.nome,dataInicio:projeto.data_inicio,dataFim:projeto.data_fim,concluido}}/>
  {dialog}
 </div>;
}
