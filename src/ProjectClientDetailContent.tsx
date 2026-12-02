import {useCallback,useEffect,useState} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {Link} from 'react-router-dom';
import {RecordsContent} from './RecordsContent';
import {activateProject,deactivateProject,newDocumentId,scopeBridgeAvailable,
        type ProjectScope} from './projectScope';

type ProjetoInfo={nome:string;status:string;archived_at:string|null;data_inicio:string|null;data_fim:string|null;cliente_id:string|null};

/* Pasta de um cliente dentro do projeto: ativa o vínculo automático por cliente
   ao abrir e mostra a mesma tela de Registros (cards, cronômetro, filtros,
   lista e edição) filtrada por este projeto e este cliente. */
export function ProjectClientDetailContent({db,userId,projetoId,clienteId}:{
 db:SupabaseClient;userId:string;projetoId:string;clienteId:string;
}){
 const [projeto,setProjeto]=useState<ProjetoInfo|null>(null);
 const [clienteNome,setClienteNome]=useState('');
 const [loading,setLoading]=useState(true);
 const [erro,setErro]=useState('');
 const [escopo,setEscopo]=useState<ProjectScope|null>(null);
 /* Começa falso (pessimista): só vira true depois que load() confirmar o
    vínculo, para a sessão de captura nunca abrir antes dessa checagem. */
 const [vinculado,setVinculado]=useState(false);
 /* Cliente único (projetos.cliente_id): a pasta vale, mas o vínculo de captura
    é o do projeto — todo registro dele já pertence a esse cliente. */
 const [legado,setLegado]=useState(false);

 const load=useCallback(async()=>{
  setLoading(true);
  const [p,c,vinc]=await Promise.all([
   db.from('projetos').select('nome,status,archived_at,data_inicio,data_fim,cliente_id').eq('id',projetoId).maybeSingle(),
   db.from('clientes').select('nome').eq('id',clienteId).maybeSingle(),
   db.from('projeto_clientes').select('projeto_id').eq('projeto_id',projetoId).eq('cliente_id',clienteId).maybeSingle(),
  ]);
  setErro(p.error?.message||c.error?.message||'');
  const info=(p.data||null) as ProjetoInfo|null;
  setProjeto(info);
  setClienteNome(c.data?.nome||'');
  const ehLegado=!!info&&info.cliente_id===clienteId;
  setLegado(ehLegado);
  setVinculado(!!vinc.data||ehLegado);
  setLoading(false);
 },[db,projetoId,clienteId]);

 useEffect(()=>{void load()},[load]);

 const concluido=projeto?.status==='concluido';

 /* Mesmo vínculo automático da página do projeto, um nível abaixo: ativa o
    cliente dentro do foco do projeto ao abrir esta pasta, encerra ao sair.
    Uma pasta sem vínculo (removido depois de um link antigo/favorito) ou de
    projeto concluído não pode abrir sessão de captura — o servidor rejeitaria
    os segmentos mesmo assim, e o design prevê impedir a abertura, não tentar
    e falhar. */
 useEffect(()=>{
  if(!scopeBridgeAvailable||!projeto||projeto.status!=='em_andamento'||!!projeto.archived_at||!vinculado)return;
  let vivo=true;
  const documento=newDocumentId();
  let sessao='';
  void activateProject(projetoId,documento,legado?undefined:clienteId).then(estado=>{
   if(!vivo){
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
 },[projetoId,clienteId,projeto?.status,projeto?.archived_at,vinculado,legado]);

 if(loading&&!projeto) return <p style={{color:'var(--muted)',fontSize:11,padding:'24px 0'}}>Carregando cliente…</p>;

 /* Link antigo/favorito para um cliente já desvinculado, ou para um projeto
    já concluído: a pasta não abre mais (o histórico continua preservado,
    só a captura automática que não pode reabrir aqui). */
 if(!projeto||!vinculado||concluido) return <section className="d-card d-pad">
  <div className="d-panelhead"><h2>Pasta indisponível</h2></div>
  <p style={{color:'var(--muted)',fontSize:11}}>
   {!projeto?'Projeto não encontrado ou sem acesso.'
    :!vinculado
    ?'Este cliente não está mais vinculado a este projeto. O histórico de horas já registrado continua preservado.'
    :'Este projeto está concluído. O histórico de horas já registrado continua preservado.'}
  </p>
  <Link to={`/projetos/${projetoId}`} className="d-btn" style={{marginTop:12,display:'inline-block'}}>← Voltar ao projeto</Link>
 </section>;

 const ativo=escopo?.state==='active'&&escopo.projectId===projetoId&&(legado||escopo.clientId===clienteId);

 const topo=<>
  <section className="d-card pc-head">
   <span className="pf-icon pc-icon" aria-hidden="true">
    <svg viewBox="0 0 24 24"><path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V7z"/></svg>
   </span>
   <div className="pc-body">
    <div className="d-eyebrow">PASTA DO CLIENTE</div>
    <h2>{clienteNome||'Cliente'}</h2>
    <small>Projeto: <Link to={`/projetos/${projetoId}`}>{projeto.nome}</Link></small>
   </div>
   <Link to={`/projetos/${projetoId}`} className="rg-btn pc-back">
    <svg viewBox="0 0 24 24"><path d="M15 6l-6 6 6 6"/></svg>Voltar ao projeto
   </Link>
  </section>

  {ativo&&
   <p className="d-scopebar" role="status">
    <i aria-hidden="true"/> Novas atividades estão sendo registradas para este cliente.
    <small>Enquanto esta página estiver aberta. Trabalhar em outros programas continua contando.</small>
   </p>}
  {escopo&&escopo.state!=='active'&&escopo.state!=='inactive'&&
   <p className="d-scopebar off" role="status">
    <i aria-hidden="true"/> Vínculo automático indisponível.
    <small>{escopo.error||'Instale e autorize a extensão GestHora para registrar automaticamente.'}</small>
   </p>}
  {!scopeBridgeAvailable&&
   <p className="d-scopebar off" role="status">
    <i aria-hidden="true"/> Registro automático desligado nesta janela.
    <small>Abra esta pasta pela extensão GestHora para que as atividades capturadas venham para este cliente.</small>
   </p>}

  {erro&&<p className="grid-notice" style={{borderRadius:6}}>{erro}</p>}
 </>;

 return <div className="d-projdetail">
  <RecordsContent db={db} userId={userId} topo={topo}
   projeto={{id:projetoId,nome:projeto.nome,dataInicio:projeto.data_inicio,dataFim:projeto.data_fim,concluido}}
   cliente={{id:clienteId,nome:clienteNome}}/>
 </div>;
}
