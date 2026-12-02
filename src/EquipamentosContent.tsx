import {useCallback,useEffect,useMemo,useState} from 'react';
import type {FormEvent} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {PageHead} from './DashboardLayout';
import {grupos,modeloLimpo,pendencias,porPessoa,temSerie} from './equipamentos';
import type {Equipamento,Status} from './equipamentos';
import './equipamentos.css';

/* Equipamentos (23/11/2026) — só administradores (o banco também restringe:
   migração 20261123190000_equipamentos). Abre por pessoa (24/11/2026); também
   estoque agrupado, histórico e lista completa. Movimentar sempre
   passa pela RPC movimentar_equipamento, que valida a transição e grava o
   histórico; cadastrar passa por cadastrar_equipamento (registra a entrada). */

type Tipo='entrada'|'entrega'|'transferencia'|'devolucao'|'manutencao'|'retorno'|'baixa';
type Movimento={
 id:string;equipamento_id:string;tipo:Tipo;status_anterior:Status|null;status_novo:Status;
 de_responsavel_nome:string|null;para_responsavel_nome:string|null;observacao:string|null;data:string;created_at:string;
 equipamentos:{nome:string;patrimonio:string|null}|null;
 de_setor:{name:string}|null;para_setor:{name:string}|null;autor:{full_name:string}|null;
};
type Pessoa={id:string;full_name:string;department_id:string|null};
type Setor={id:string;name:string};
type Aba='pessoas'|'estoque'|'movimentacoes'|'lista';

const STATUS:Record<Status,{label:string;cls:string}>={
 uso:{label:'Em uso',cls:'sent'},
 estoque:{label:'No estoque',cls:'draft'},
 manutencao:{label:'No conserto',cls:'pend'},
 baixado:{label:'Descartado',cls:'bad'},
};
/* O que aconteceu (histórico) e o que a pessoa pode fazer agora (botões). */
const TIPO:Record<Tipo,string>={
 entrada:'Entrou no estoque',entrega:'Entregue',transferencia:'Passado para outra pessoa',devolucao:'Devolvido ao estoque',
 manutencao:'Enviado para conserto',retorno:'Voltou do conserto',baixa:'Descartado',
};
const ACAO:Record<Tipo,string>={
 entrada:'Colocar no estoque',entrega:'Entregar a alguém',transferencia:'Passar para outra pessoa',devolucao:'Devolver ao estoque',
 manutencao:'Enviar para conserto',retorno:'Voltou do conserto',baixa:'Descartar',
};
const PERMITIDOS:Record<Status,Tipo[]>={
 estoque:['entrega','manutencao','baixa'],
 uso:['transferencia','devolucao','manutencao'],
 manutencao:['retorno','baixa'],
 baixado:[],
};
const PRECISA_RESPONSAVEL:Tipo[]=['entrega','transferencia'];
const OUTRA='__outra__';

const hojeISO=()=>{const d=new Date();return [d.getFullYear(),String(d.getMonth()+1).padStart(2,'0'),String(d.getDate()).padStart(2,'0')].join('-')};
const dataCurta=(v:string)=>new Date(v).toLocaleDateString('pt-BR',{day:'2-digit',month:'2-digit',year:'numeric'});
const dataHora=(v:string)=>new Date(v).toLocaleString('pt-BR',{day:'2-digit',month:'2-digit',year:'numeric',hour:'2-digit',minute:'2-digit'});
function explicar(m:string){
 if(m.includes('equipamentos_patrimonio_uk'))return 'Já existe um equipamento com esse patrimônio.';
 return m;
}

const SELECT_EQUIP='id,nome,tipo,marca_modelo,numero_serie,patrimonio,observacao,status,responsavel_id,responsavel_nome,department_id,updated_at,departments(name)';
const SELECT_MOV='id,equipamento_id,tipo,status_anterior,status_novo,de_responsavel_nome,para_responsavel_nome,observacao,data,created_at,'
 +'equipamentos(nome,patrimonio),de_setor:departments!equipamento_movimentacoes_de_department_id_fkey(name),'
 +'para_setor:departments!equipamento_movimentacoes_para_department_id_fkey(name),autor:profiles!equipamento_movimentacoes_created_by_fkey(full_name)';

export function EquipamentosContent({db}:{db:SupabaseClient}){
 const [itens,setItens]=useState<Equipamento[]>([]);
 const [movs,setMovs]=useState<Movimento[]>([]);
 const [pessoas,setPessoas]=useState<Pessoa[]>([]);
 const [setores,setSetores]=useState<Setor[]>([]);
 const [loading,setLoading]=useState(true);
 const [erro,setErro]=useState('');
 const [aba,setAba]=useState<Aba>('pessoas');
 const [busca,setBusca]=useState('');
 const [soPendentes,setSoPendentes]=useState(false);

 /* Painel lateral: cadastro/edição ou movimentação. */
 const [painel,setPainel]=useState<null|{modo:'novo'}|{modo:'editar';e:Equipamento}|{modo:'mover';e:Equipamento}|{modo:'ver';id:string}>(null);
 const [fNome,setFNome]=useState(''),[fTipo,setFTipo]=useState(''),[fMarca,setFMarca]=useState(''),[fSerie,setFSerie]=useState(''),[fPat,setFPat]=useState(''),[fObs,setFObs]=useState('');
 const [mTipo,setMTipo]=useState<Tipo>('entrega'),[mPessoa,setMPessoa]=useState(''),[mNome,setMNome]=useState(''),[mSetor,setMSetor]=useState(''),[mData,setMData]=useState(hojeISO()),[mObs,setMObs]=useState('');
 const [salvando,setSalvando]=useState(false),[fErr,setFErr]=useState('');

 const carregar=useCallback(async()=>{
  setErro('');
  const [e,m,p,s]=await Promise.all([
   db.from('equipamentos').select(SELECT_EQUIP).order('nome'),
   db.from('equipamento_movimentacoes').select(SELECT_MOV).order('data',{ascending:false}).order('created_at',{ascending:false}).limit(500),
   db.from('profiles').select('id,full_name,department_id').eq('active',true).order('full_name'),
   db.from('departments').select('id,name').order('name'),
  ]);
  if(e.error||m.error){setErro((e.error||m.error)!.message);setLoading(false);return}
  setItens((e.data||[]) as unknown as Equipamento[]);
  setMovs((m.data||[]) as unknown as Movimento[]);
  setPessoas((p.data||[]) as Pessoa[]);
  setSetores((s.data||[]) as Setor[]);
  setLoading(false);
 },[db]);
 useEffect(()=>{void carregar()},[carregar]);

 const contagem=useMemo(()=>({
  total:itens.filter(i=>i.status!=='baixado').length,
  uso:itens.filter(i=>i.status==='uso').length,
  estoque:itens.filter(i=>i.status==='estoque').length,
  manutencao:itens.filter(i=>i.status==='manutencao').length,
  baixado:itens.filter(i=>i.status==='baixado').length,
  pendentes:itens.filter(i=>pendencias(i).length>0).length,
  pessoas:porPessoa(itens).length,
 }),[itens]);

 const termo=busca.trim().toLocaleLowerCase('pt-BR');
 const casa=(...v:(string|null|undefined)[])=>!termo||v.some(x=>x?.toLocaleLowerCase('pt-BR').includes(termo));
 const lista=itens
  .filter(i=>!soPendentes||pendencias(i).length>0)
  .filter(i=>casa(i.nome,i.tipo,i.marca_modelo,i.numero_serie,i.patrimonio,i.responsavel_nome,i.departments?.name));
 const pessoasLista=porPessoa(lista);
 const estoque=grupos(lista,'estoque'),conserto=grupos(lista,'manutencao');
 const listaMovs=movs
  .filter(m=>casa(m.equipamentos?.nome,m.equipamentos?.patrimonio,m.de_responsavel_nome,m.para_responsavel_nome,m.para_setor?.name,m.de_setor?.name,m.observacao,TIPO[m.tipo]));
 const aberto=painel?.modo==='ver'?itens.find(i=>i.id===painel.id):undefined;
 const ver=(id:string)=>{setFErr('');setPainel({modo:'ver',id})};

 function abrirNovo(){
  setFNome('');setFTipo('');setFMarca('');setFSerie('');setFPat('');setFObs('');setFErr('');setPainel({modo:'novo'});
 }
 function abrirEditar(e:Equipamento){
  setFNome(e.nome);setFTipo(e.tipo||'');setFMarca(e.marca_modelo||'');setFSerie(e.numero_serie||'');setFPat(e.patrimonio||'');setFObs(e.observacao||'');setFErr('');
  setPainel({modo:'editar',e});
 }
 function abrirMover(e:Equipamento,tipo:Tipo){
  setMTipo(tipo);setMPessoa('');setMNome('');setMSetor('');setMData(hojeISO());setMObs('');setFErr('');
  setPainel({modo:'mover',e});
 }

 async function salvarEquip(ev:FormEvent){
  ev.preventDefault();
  if(!painel||painel.modo==='mover'||painel.modo==='ver')return;
  if(!fNome.trim()){setFErr('Informe o nome do equipamento.');return}
  setSalvando(true);setFErr('');
  const res=painel.modo==='novo'
   ?await db.rpc('cadastrar_equipamento',{p_nome:fNome,p_tipo:fTipo,p_marca_modelo:fMarca,p_numero_serie:fSerie,p_patrimonio:fPat,p_observacao:fObs})
   :await db.from('equipamentos').update({nome:fNome.trim(),tipo:fTipo.trim()||null,marca_modelo:fMarca.trim()||null,numero_serie:fSerie.trim()||null,
     patrimonio:fPat.trim()||null,observacao:fObs.trim()||null,updated_at:new Date().toISOString()}).eq('id',painel.e.id);
  setSalvando(false);
  if(res.error){setFErr(explicar(res.error.message));return}
  setPainel(painel.modo==='editar'?{modo:'ver',id:painel.e.id}:null);
  await carregar();
 }

 async function salvarMov(ev:FormEvent){
  ev.preventDefault();
  if(!painel||painel.modo!=='mover')return;
  const precisa=PRECISA_RESPONSAVEL.includes(mTipo);
  if(precisa&&!mPessoa){setFErr('Escolha o responsável.');return}
  if(precisa&&mPessoa===OUTRA&&!mNome.trim()){setFErr('Informe o nome do responsável.');return}
  setSalvando(true);setFErr('');
  const {error}=await db.rpc('movimentar_equipamento',{
   p_equipamento_id:painel.e.id,p_tipo:mTipo,
   p_responsavel_id:precisa&&mPessoa!==OUTRA?mPessoa:null,
   p_responsavel_nome:precisa&&mPessoa===OUTRA?mNome.trim():null,
   p_department_id:precisa&&mSetor?mSetor:null,
   p_observacao:mObs.trim()||null,
   /* Hoje: horário atual (o banco usa now()); outro dia: meio-dia daquela data. */
   p_data:mData===hojeISO()?null:new Date(`${mData}T12:00:00`).toISOString(),
  });
  setSalvando(false);
  if(error){setFErr(explicar(error.message));return}
  setPainel({modo:'ver',id:painel.e.id});
  await carregar();
 }

 const escolherPessoa=(id:string)=>{
  setMPessoa(id);
  const p=pessoas.find(x=>x.id===id);
  setMSetor(p?.department_id||'');
 };
 const precisaResp=PRECISA_RESPONSAVEL.includes(mTipo);

 const avisos=(e:Equipamento)=><span className="eq-tags">
  {e.status==='estoque'&&/lacrad/i.test(e.observacao||'')&&<span className="eq-tag neutral">lacrado</span>}
  {pendencias(e).length>0&&<span className="eq-tag">⚠ {pendencias(e).join(', ')}</span>}
 </span>;
 const blocoGrupos=(titulo:string,gs:ReturnType<typeof grupos>,vazio:string)=>{
  const n=gs.reduce((t,g)=>t+g.itens.length,0);
  return <div className="eq-block"><h3>{titulo} · {n} {n===1?'item':'itens'}</h3>
   {gs.length===0?<p className="eq-note">{vazio}</p>:gs.map(g=><details className="eq-group" key={g.chave} open={Boolean(termo)||undefined}>
    <summary><span>{g.modelo} <small>{g.tipo}</small></span><b>{g.itens.length} {g.itens.length===1?'unidade':'unidades'}</b></summary>
    <ul className="eq-list">{g.itens.map(e=><li key={e.id}><button type="button" className="eq-row" onClick={()=>ver(e.id)}>
     <span className="eq-row-t">{e.tipo||'Item'}</span><span className="eq-row-m">{e.numero_serie?`S/N ${e.numero_serie}`:temSerie(e)?'Sem S/N':modeloLimpo(e)}</span>{avisos(e)}
    </button></li>)}</ul>
   </details>)}
  </div>;
 };

 return <>
  <PageHead
   eyebrow="GESTÃO · ADMINISTRADORES"
   title="Equipamentos"
   subtitle="Onde está cada equipamento, com quem e em qual setor."
   action={<div className="rg-headactions">
    <button type="button" className="rg-btn primary" onClick={abrirNovo}>
     <svg viewBox="0 0 24 24"><path d="M12 5v14M5 12h14"/></svg>Novo equipamento
    </button>
   </div>}
  />

  <section className="rg-kpis eq-kpis" aria-label="Resumo">
   <article className="rg-kpi"><div className="rg-kpi-label">Total</div><div className="rg-kpi-value">{loading?'—':contagem.total}</div><div className="rg-kpi-foot">{[contagem.manutencao>0&&`${contagem.manutencao} no conserto`,contagem.baixado>0&&`${contagem.baixado} descartados, fora da conta`].filter(Boolean).join(' · ')||'Equipamentos da empresa'}</div></article>
   <article className="rg-kpi"><div className="rg-kpi-label">Em uso</div><div className="rg-kpi-value">{loading?'—':contagem.uso}</div><div className="rg-kpi-foot">{contagem.pessoas===1?'Com 1 responsável':`Com ${contagem.pessoas} responsáveis`}</div></article>
   <article className="rg-kpi"><div className="rg-kpi-label">No estoque</div><div className="rg-kpi-value">{loading?'—':contagem.estoque}</div><div className="rg-kpi-foot">Disponíveis para entrega</div></article>
   <article className={`rg-kpi${contagem.pendentes>0?' warn':''}`}><div className="rg-kpi-label">A completar</div><div className="rg-kpi-value">{loading?'—':contagem.pendentes}</div><div className="rg-kpi-foot">Falta S/N, modelo ou conferir</div></article>
  </section>

  <section className="rg-panel">
   <div className="rg-toolbar">
    <div className="rg-seg" role="group" aria-label="Visão">
     {([['pessoas','Por pessoa'],['estoque','Estoque'],['movimentacoes','Histórico'],['lista','Lista completa']] as [Aba,string][]).map(([a,l])=>
      <button key={a} type="button" className={aba===a?'on':''} aria-pressed={aba===a} onClick={()=>setAba(a)}>{l}</button>)}
    </div>
    <label className="rg-field rg-search">
     <svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/></svg>
     <span className="d-sronly">Buscar</span>
     <input value={busca} onChange={ev=>setBusca(ev.target.value)} placeholder={aba==='movimentacoes'?'Buscar equipamento, pessoa, setor…':'Buscar pessoa, item, S/N ou setor…'}/>
    </label>
   </div>

   {aba!=='movimentacoes'&&contagem.pendentes>0&&<div className="rg-chips">
    <button type="button" className={`rg-chip${soPendentes?' on':''}`} aria-pressed={soPendentes} onClick={()=>setSoPendentes(v=>!v)}>⚠ Mostrar só o que falta completar <span>{contagem.pendentes}</span></button>
   </div>}

   {erro&&<p className="o-alert" role="alert" style={{margin:'12px 16px'}}>{erro}</p>}

   {loading
    ?<div className="rg-empty">Carregando equipamentos…</div>
    :itens.length===0&&aba!=='movimentacoes'&&!erro
    ?<div className="rg-empty">Nenhum equipamento cadastrado. Use “Novo equipamento” para começar.</div>
    :aba==='pessoas'
    ?(pessoasLista.length===0
      ?<div className="rg-empty">Nenhuma pessoa encontrada.</div>
      :<div className="eq-people">{pessoasLista.map(p=><article className="eq-person" key={p.chave}>
        <div className="eq-person-head"><div><h3>{p.nome}</h3><p>{p.setor||'Sem setor'}</p></div><span>{p.itens.length} {p.itens.length===1?'item':'itens'}</span></div>
        <ul className="eq-list">{p.itens.map(e=><li key={e.id}><button type="button" className="eq-row" onClick={()=>ver(e.id)}>
         <span className="eq-row-t">{e.tipo||'Item'}</span><span className="eq-row-m">{modeloLimpo(e)}</span>{avisos(e)}
        </button></li>)}</ul>
       </article>)}</div>)
    :aba==='estoque'
    ?<>{blocoGrupos('Disponíveis para entregar',estoque,'Nada disponível aqui.')}{conserto.length>0&&blocoGrupos('No conserto',conserto,'')}</>
    :aba==='lista'
    ?(lista.length===0
      ?<div className="rg-empty">Nenhum equipamento encontrado.</div>
      :<div className="rg-tablewrap"><table className="rg-table eq-table">
        <thead><tr><th>Equipamento</th><th>S/N e patrimônio</th><th>Situação</th><th>Responsável</th><th>Setor</th><th>Desde</th><th className="r rg-opscol"><span className="d-sronly">Ações</span></th></tr></thead>
        <tbody>{lista.map(e=><tr key={e.id} className="rg-item">
         <td className="c-act"><div className="rg-act-text"><div className="rg-act-t" title={e.nome}><button type="button" className="eq-open" onClick={()=>ver(e.id)}>{e.nome}</button></div><div className="rg-act-s">{[e.tipo,e.marca_modelo].filter(Boolean).join(' · ')||'—'}</div></div></td>
         <td className="c-time"><div className="eq-pat">{e.numero_serie||'—'}</div>{e.patrimonio&&<div className="rg-act-s">Patrimônio {e.patrimonio}</div>}</td>
         <td className="c-st"><span className={`rg-status ${STATUS[e.status].cls}`}>{STATUS[e.status].label}</span></td>
         <td className="c-ctx">{e.responsavel_nome||<span className="rg-none">—</span>}</td>
         <td className="c-cli">{e.departments?.name||<span className="rg-none">—</span>}</td>
         <td className="c-dur">{dataCurta(e.updated_at)}</td>
         <td className="c-ops r"><div className="rg-ops eq-ops">
          <button type="button" className="rg-btn sm" onClick={()=>ver(e.id)} aria-label={`Abrir ${e.nome}`}>Abrir</button>
         </div></td>
        </tr>)}</tbody>
       </table></div>)
    :(listaMovs.length===0
      ?<div className="rg-empty">Nada encontrado no histórico.</div>
      :<div className="rg-tablewrap"><table className="rg-table eq-table eq-movs">
        <thead><tr><th>Data</th><th>Equipamento</th><th>O que aconteceu</th><th>De</th><th>Para</th><th>Observação</th><th>Por</th></tr></thead>
        <tbody>{listaMovs.map(m=><tr key={m.id} className="rg-item">
         <td className="c-time"><span className="rg-time">{dataHora(m.data)}</span></td>
         <td className="c-act"><div className="rg-act-text"><div className="rg-act-t">{m.equipamentos?.nome||'—'}</div>{m.equipamentos?.patrimonio&&<div className="rg-act-s">{m.equipamentos.patrimonio}</div>}</div></td>
         <td className="c-st"><span className={`rg-status ${STATUS[m.status_novo].cls}`}>{TIPO[m.tipo]}</span></td>
         <td className="c-ctx">{m.de_responsavel_nome?<><div>{m.de_responsavel_nome}</div>{m.de_setor&&<div className="rg-act-s">{m.de_setor.name}</div>}</>:<span className="rg-none">{m.status_anterior?STATUS[m.status_anterior].label:'—'}</span>}</td>
         <td className="c-cli">{m.para_responsavel_nome?<><div>{m.para_responsavel_nome}</div>{m.para_setor&&<div className="rg-act-s">{m.para_setor.name}</div>}</>:<span className="rg-none">{STATUS[m.status_novo].label}</span>}</td>
         <td className="c-dur eq-obs">{m.observacao||<span className="rg-none">—</span>}</td>
         <td className="c-ops">{m.autor?.full_name||<span className="rg-none">—</span>}</td>
        </tr>)}</tbody>
       </table></div>)}

   <div className="rg-foot">
    {aba==='movimentacoes'
     ?<span>{listaMovs.length} {listaMovs.length===1?'registro':'registros'}{movs.length>=500?' (últimas 500)':''}</span>
     :aba==='pessoas'?<span>{pessoasLista.length} {pessoasLista.length===1?'responsável':'responsáveis'} · {pessoasLista.reduce((t,p)=>t+p.itens.length,0)} itens em uso</span>
     :aba==='estoque'?<span>Clique em um modelo para ver cada unidade</span>
     :<span>Exibindo {lista.length} de {itens.length} equipamentos</span>}
   </div>
  </section>

  <div className={`rg-scrim${painel?' show':''}`} onClick={()=>{if(!salvando)setPainel(null)}}/>
  <aside className={`rg-drawer${painel?' show':''}`} aria-label={painel?.modo==='ver'?'Ficha do equipamento':painel?.modo==='mover'?'Movimentar equipamento':painel?.modo==='editar'?'Editar equipamento':'Novo equipamento'} aria-hidden={!painel}>
   {aberto&&<>
    <div className="rg-drawer-head">
     <span className="d-eyebrow">{aberto.tipo||'Equipamento'}</span>
     <h3>{modeloLimpo(aberto)}</h3>
     <p className="rg-form-note">
      <span className={`rg-status ${STATUS[aberto.status].cls}`}>{STATUS[aberto.status].label}</span>
      {aberto.responsavel_nome&&<> com {aberto.responsavel_nome}{aberto.departments?` · ${aberto.departments.name}`:''}</>}
     </p>
    </div>
    <div className="eq-detail">
     {pendencias(aberto).length>0&&<p className="eq-tag" style={{margin:0,whiteSpace:'normal'}}>⚠ {pendencias(aberto).join(', ')}. Use “Editar dados” para completar{pendencias(aberto).includes('conferir se existe')?' e apague a anotação depois de conferir':''}.</p>}
     <dl className="eq-facts">
      {(temSerie(aberto)||aberto.numero_serie)&&<div><dt>Número de série</dt><dd>{aberto.numero_serie||'não informado'}</dd></div>}
      <div><dt>Marca e modelo</dt><dd>{aberto.marca_modelo||'não informado'}</dd></div>
      {aberto.patrimonio&&<div><dt>Patrimônio</dt><dd>{aberto.patrimonio}</dd></div>}
     </dl>
     <div className="eq-acts">
      {PERMITIDOS[aberto.status].map((t,i)=><button key={t} type="button" className={`rg-btn${i===0?' primary':''}`} onClick={()=>abrirMover(aberto,t)}>{ACAO[t]}</button>)}
      <button type="button" className="rg-btn" onClick={()=>abrirEditar(aberto)}>Editar dados</button>
     </div>
     {aberto.observacao&&<div><h4>Anotações</h4><p className="eq-note">{aberto.observacao}</p></div>}
     <div><h4>Histórico</h4><ul className="eq-hist">{movs.filter(m=>m.equipamento_id===aberto.id).map(m=><li key={m.id}>
      {TIPO[m.tipo]}{m.para_responsavel_nome?` · ${m.para_responsavel_nome}`:''}
      <small>{dataHora(m.data)}{m.autor?` · por ${m.autor.full_name}`:''}{m.observacao?` · ${m.observacao}`:''}</small>
     </li>)}</ul></div>
    </div>
    <div className="rg-drawer-actions"><button type="button" className="rg-btn lg" onClick={()=>setPainel(null)}>Fechar</button></div>
   </>}

   {painel&&(painel.modo==='novo'||painel.modo==='editar')&&<form className="rg-form" onSubmit={salvarEquip}>
    <div className="rg-drawer-head"><span className="d-eyebrow">Equipamento</span><h3>{painel.modo==='novo'?'Novo equipamento':'Editar equipamento'}</h3></div>
    <div className="rg-form-fields">
     <label className="rg-fl"><span>Nome</span><input className="rg-in" value={fNome} maxLength={120} autoFocus onChange={ev=>setFNome(ev.target.value)} placeholder="Ex.: Notebook Dell Latitude 5440"/></label>
     <div className="rg-form-row">
      <label className="rg-fl"><span>Tipo</span><input className="rg-in" list="eq-tipos" value={fTipo} maxLength={60} onChange={ev=>setFTipo(ev.target.value)} placeholder="Notebook, monitor…"/></label>
      <label className="rg-fl"><span>Marca / modelo</span><input className="rg-in" value={fMarca} maxLength={120} onChange={ev=>setFMarca(ev.target.value)}/></label>
     </div>
     <datalist id="eq-tipos">{['Notebook','Desktop','Monitor','Celular','Tablet','Headset','Teclado','Mouse','Impressora','Nobreak'].map(t=><option key={t} value={t}/>)}</datalist>
     <div className="rg-form-row">
      <label className="rg-fl"><span>Patrimônio <i>· opcional</i></span><input className="rg-in" value={fPat} maxLength={60} onChange={ev=>setFPat(ev.target.value)}/></label>
      <label className="rg-fl"><span>Nº de série <i>· opcional</i></span><input className="rg-in" value={fSerie} maxLength={80} onChange={ev=>setFSerie(ev.target.value)}/></label>
     </div>
     <label className="rg-fl"><span>Observação <i>· opcional</i></span><textarea className="rg-in rg-textarea" value={fObs} maxLength={1000} onChange={ev=>setFObs(ev.target.value)}/></label>
     {painel.modo==='novo'&&<p className="rg-form-note">O equipamento entra em estoque. Para entregar a alguém, abra o item depois de salvar.</p>}
     {fErr&&<p className="o-alert" role="alert">{fErr}</p>}
    </div>
    <div className="rg-drawer-actions">
     <button type="button" className="rg-btn lg" onClick={()=>setPainel(null)}>Cancelar</button>
     <button type="submit" className="rg-btn lg primary" disabled={salvando}>{salvando?'Salvando…':'Salvar'}</button>
    </div>
   </form>}

   {painel&&painel.modo==='mover'&&<form className="rg-form" onSubmit={salvarMov}>
    <div className="rg-drawer-head">
     <span className="d-eyebrow">{ACAO[mTipo]}</span>
     <h3>{painel.e.nome}</h3>
     <p className="rg-form-note">
      Agora: <span className={`rg-status ${STATUS[painel.e.status].cls}`}>{STATUS[painel.e.status].label}</span>
      {painel.e.responsavel_nome&&<> com {painel.e.responsavel_nome}{painel.e.departments?` · ${painel.e.departments.name}`:''}</>}
     </p>
    </div>
    <div className="rg-form-fields">
     <fieldset className="eq-tipos">
      <legend>O que você quer fazer?</legend>
      {PERMITIDOS[painel.e.status].map(t=><label key={t} className={`eq-tipo${mTipo===t?' on':''}`}>
       <input type="radio" name="eq-tipo" checked={mTipo===t} onChange={()=>setMTipo(t)}/>{ACAO[t]}
      </label>)}
     </fieldset>
     {precisaResp&&<>
      <label className="rg-fl"><span>{mTipo==='transferencia'?'Novo responsável':'Responsável'}</span>
       <select className="rg-in" value={mPessoa} onChange={ev=>escolherPessoa(ev.target.value)}>
        <option value="">Selecione</option>
        {pessoas.filter(p=>p.id!==painel.e.responsavel_id).map(p=><option key={p.id} value={p.id}>{p.full_name}</option>)}
        <option value={OUTRA}>Outra pessoa (sem login)</option>
       </select>
      </label>
      {mPessoa===OUTRA&&<label className="rg-fl"><span>Nome do responsável</span><input className="rg-in" value={mNome} maxLength={120} onChange={ev=>setMNome(ev.target.value)} placeholder="Ex.: estagiário, terceiro"/></label>}
      <label className="rg-fl"><span>Setor</span>
       <select className="rg-in" value={mSetor} onChange={ev=>setMSetor(ev.target.value)}>
        <option value="">Sem setor</option>
        {setores.map(s=><option key={s.id} value={s.id}>{s.name}</option>)}
       </select>
      </label>
     </>}
     <label className="rg-fl"><span>Data</span><input className="rg-in" type="date" value={mData} max={hojeISO()} onChange={ev=>setMData(ev.target.value||hojeISO())}/></label>
     <label className="rg-fl"><span>Observação <i>· opcional</i></span><textarea className="rg-in rg-textarea" value={mObs} maxLength={1000} onChange={ev=>setMObs(ev.target.value)} placeholder={mTipo==='manutencao'?'Ex.: tela trincada, enviado à assistência':''}/></label>
     {fErr&&<p className="o-alert" role="alert">{fErr}</p>}
    </div>
    <div className="rg-drawer-actions">
     <button type="button" className="rg-btn lg" onClick={()=>setPainel(null)}>Cancelar</button>
     <button type="submit" className="rg-btn lg primary" disabled={salvando}>{salvando?'Salvando…':'Confirmar'}</button>
    </div>
   </form>}
  </aside>
 </>;
}
