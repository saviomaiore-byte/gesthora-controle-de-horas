import {useCallback,useEffect,useMemo,useState} from 'react';
import type {FormEvent,ReactNode} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {Link} from 'react-router-dom';
import {PageHead} from './DashboardLayout';
import {Avatar,useAvatarUrls} from './avatars';
import {TarefaDetalhe,carregarTarefas,STATUS_TAREFA,dataBR,horasMin,type Tarefa} from './TarefaDetalhe';
import {TeamDayContent} from './TeamDayContent';
import './team.css';

/* Painel da equipe (gestor/admin): pessoas da mesma empresa, com as horas que
   já viraram apontamento, registros de cada uma e tarefas atribuídas. Os dados
   vêm das funções equipe_resumo/equipe_dia/tarefas_da_pessoa, que checam
   a empresa no banco. Carga de referência: 8h por dia útil (seg–sex). */

type Pessoa={id:string;full_name:string;cargo:string|null;avatar_key:string|null;role:string;trabalhando:boolean;
 min_hoje:number;min_semana:number;min_mes:number;tarefas_abertas:number};

const DIA_MIN=8*60;
const iso=(d:Date)=>[d.getFullYear(),String(d.getMonth()+1).padStart(2,'0'),String(d.getDate()).padStart(2,'0')].join('-');
const clock=(min:number)=>{const s=Math.round(min*60);return [Math.floor(s/3600),Math.floor(s/60)%60,s%60].map(n=>String(n).padStart(2,'0')).join(':')};
const hhmm=(min:number)=>`${String(Math.floor(min/60)).padStart(2,'0')}:${String(Math.floor(min%60)).padStart(2,'0')}`;
const WEEKDAY=['Domingo','Segunda','Terça','Quarta','Quinta','Sexta','Sábado'];
const MESES=['Janeiro','Fevereiro','Março','Abril','Maio','Junho','Julho','Agosto','Setembro','Outubro','Novembro','Dezembro'];
const PAPEL:Record<string,string>={admin:'Administrador',manager:'Gestor',employee:'Colaborador'};

function inicioSemana(){const d=new Date();d.setDate(d.getDate()-((d.getDay()+6)%7));return iso(d)}
/* Carga de referência: 8h por dia útil (seg–sex). Semana = 5 dias úteis;
   mês = dias úteis do mês inteiro (outubro/2026: 22 → 176h). */
function diasUteisDoMes(){
 const hoje=new Date();let n=0;
 for(let d=new Date(hoje.getFullYear(),hoje.getMonth(),1);d.getMonth()===hoje.getMonth();d.setDate(d.getDate()+1)){const w=d.getDay();if(w!==0&&w!==6)n++}
 return n;
}
const metas=()=>({dia:DIA_MIN,semana:5*DIA_MIN,mes:diasUteisDoMes()*DIA_MIN});

/* ═════════ Equipe ═════════ */
export function TeamContent({db}:{db:SupabaseClient}){
 const [pessoas,setPessoas]=useState<Pessoa[]>([]);
 const [loading,setLoading]=useState(true);
 const [erro,setErro]=useState('');
 const [busca,setBusca]=useState('');
 const [cargo,setCargo]=useState('');
 const [ordem,setOrdem]=useState<'nome'|'dia'|'semana'|'mes'>('nome');

 useEffect(()=>{
  let vivo=true;
  void db.rpc('equipe_resumo').then(({data,error})=>{
   if(!vivo)return;
   if(error)setErro(error.message);
   setPessoas(((data||[]) as Pessoa[]).map(p=>({...p,min_hoje:Number(p.min_hoje),min_semana:Number(p.min_semana),min_mes:Number(p.min_mes),tarefas_abertas:Number(p.tarefas_abertas)})));
   setLoading(false);
  });
  return()=>{vivo=false};
 },[db]);

 const urls=useAvatarUrls(db,pessoas.map(p=>p.avatar_key));
 const meta=metas();
 const cargos=useMemo(()=>[...new Set(pessoas.map(p=>p.cargo).filter(Boolean) as string[])].sort(),[pessoas]);
 const visiveis=useMemo(()=>{
  const q=busca.trim().toLowerCase();
  const lista=pessoas.filter(p=>(!cargo||p.cargo===cargo)&&(!q||`${p.full_name} ${p.cargo||''}`.toLowerCase().includes(q)));
  const k={dia:'min_hoje',semana:'min_semana',mes:'min_mes'} as const;
  return lista.sort((a,b)=>ordem==='nome'?a.full_name.localeCompare(b.full_name):b[k[ordem]]-a[k[ordem]]);
 },[pessoas,busca,cargo,ordem]);
 const soma=(k:'min_hoje'|'min_semana'|'min_mes')=>pessoas.reduce((s,p)=>s+p[k],0);
 const ativos=pessoas.filter(p=>p.trabalhando).length;
 const abertas=pessoas.reduce((s,p)=>s+p.tarefas_abertas,0);

 return <>
  <PageHead eyebrow="ADMINISTRAÇÃO" title="Equipe." subtitle="Horas registradas de cada pessoa da sua empresa. Visível só para gestores e administradores."/>
  {erro&&<p className="grid-notice" style={{borderRadius:6}}>{erro}</p>}
  <section className="rg-kpis">
   <article className="rg-kpi"><div className="rg-kpi-label"><i/>Equipe hoje</div><div className="rg-kpi-value">{loading?'—':clock(soma('min_hoje'))}</div>
    <div className="rg-kpi-foot"><b>{ativos}</b> de {pessoas.length} trabalhando agora</div></article>
   <article className="rg-kpi"><div className="rg-kpi-label"><i/>Equipe na semana</div><div className="rg-kpi-value">{loading?'—':clock(soma('min_semana'))}</div>
    <div className="rg-kpi-foot">média {horasMin(pessoas.length?soma('min_semana')/pessoas.length:0)} por pessoa</div></article>
   <article className="rg-kpi"><div className="rg-kpi-label"><i/>Equipe no mês</div><div className="rg-kpi-value">{loading?'—':clock(soma('min_mes'))}</div>
    <div className="rg-kpi-foot">{MESES[new Date().getMonth()].toLowerCase()} até hoje</div></article>
   <article className="rg-kpi tm-kpi-violet"><div className="rg-kpi-label"><i/>Tarefas abertas</div><div className="rg-kpi-value">{loading?'—':abertas}</div>
    <div className="rg-kpi-foot">agendadas ou em andamento</div></article>
  </section>

  <section className="rg-panel">
   <div className="rg-toolbar">
    <div className="rg-field rg-search">
     <svg viewBox="0 0 24 24"><circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/></svg>
     <input value={busca} onChange={ev=>setBusca(ev.target.value)} placeholder="Buscar pessoa ou cargo…" aria-label="Buscar"/>
    </div>
    <div className="rg-field"><select value={cargo} onChange={ev=>setCargo(ev.target.value)} aria-label="Cargo">
     <option value="">Todos os cargos</option>{cargos.map(c=><option key={c}>{c}</option>)}</select></div>
    <div className="rg-field"><select value={ordem} onChange={ev=>setOrdem(ev.target.value as typeof ordem)} aria-label="Ordenar">
     <option value="nome">Ordenar: nome</option><option value="dia">Mais horas hoje</option>
     <option value="semana">Mais horas na semana</option><option value="mes">Mais horas no mês</option></select></div>
    <span className="rg-muted">{visiveis.length} {visiveis.length===1?'pessoa':'pessoas'}</span>
   </div>
   {loading?<div className="rg-empty">Carregando equipe…</div>
    :visiveis.length===0?<div className="rg-empty">{pessoas.length?'Ninguém encontrado.':'Nenhuma pessoa ativa na sua empresa.'}</div>
    :<div className="tm-grid">{visiveis.map(p=>{
     const stat=(rot:string,min:number,m:number)=><div className="tm-stat"><small>{rot}</small><b>{hhmm(min)}</b>
      <span className="tm-bar"><i style={{width:`${Math.min(100,min/m*100)}%`}}/></span></div>;
     return <Link key={p.id} to={`/equipe/${p.id}`} className="tm-person">
      <div className="tm-top">
       <Avatar id={p.id} nome={p.full_name} url={p.avatar_key?urls[p.avatar_key]:undefined} online={p.trabalhando}/>
       <div style={{minWidth:0}}>
        <div className="tm-name">{p.full_name}</div>
        <div className="tm-role">{p.cargo||PAPEL[p.role]||'—'}</div>
        <div className={`tm-state${p.trabalhando?' on':''}`}>{p.trabalhando?'● trabalhando agora':'○ sem atividade agora'}</div>
       </div>
      </div>
      <div className="tm-stats">{stat('Hoje',p.min_hoje,meta.dia)}{stat('Semana',p.min_semana,meta.semana)}{stat('Mês',p.min_mes,meta.mes)}</div>
      <div className="tm-foot">
       <span>{p.tarefas_abertas?<span className="tm-chip violet">{p.tarefas_abertas} {p.tarefas_abertas===1?'tarefa aberta':'tarefas abertas'}</span>:'Sem tarefas abertas'}</span>
       <span>Abrir →</span>
      </div>
     </Link>;
    })}</div>}
  </section>
 </>;
}

/* ═════════ Pessoa da equipe ═════════ */
export function TeamMemberContent({db,userId,pessoaId}:{db:SupabaseClient;userId:string;pessoaId:string}){
 const [pessoa,setPessoa]=useState<Pessoa|null>(null);
 const [loading,setLoading]=useState(true);
 const [erro,setErro]=useState('');
 const [aba,setAba]=useState<'reg'|'tar'|'cal'>('reg');
 const [tarefas,setTarefas]=useState<Tarefa[]>([]);
 const [criando,setCriando]=useState(false);
 const [aberta,setAberta]=useState<Tarefa|null>(null);

 const carregar=useCallback(async()=>{
  const [r,t]=await Promise.all([db.rpc('equipe_resumo'),carregarTarefas(db,pessoaId).catch(e=>{setErro(e.message);return [] as Tarefa[]})]);
  if(r.error)setErro(r.error.message);
  const p=((r.data||[]) as Pessoa[]).find(x=>x.id===pessoaId)||null;
  setPessoa(p&&{...p,min_hoje:Number(p.min_hoje),min_semana:Number(p.min_semana),min_mes:Number(p.min_mes),tarefas_abertas:Number(p.tarefas_abertas)});
  setTarefas(t);setLoading(false);
 },[db,pessoaId]);
 useEffect(()=>{void carregar()},[carregar]);

 const urls=useAvatarUrls(db,[pessoa?.avatar_key]);
 if(loading)return <p style={{color:'var(--muted)',fontSize:11,padding:'24px 0'}}>Carregando…</p>;
 if(!pessoa)return <section className="d-card d-pad">
  <div className="d-panelhead"><h2>Pessoa não encontrada</h2></div>
  <p style={{color:'var(--muted)',fontSize:11}}>{erro||'Ela não está ativa ou não é da sua empresa.'}</p>
  <Link to="/equipe" className="d-btn" style={{marginTop:12,display:'inline-block'}}>← Voltar para a equipe</Link>
 </section>;

 const meta=metas();
 const card=(rot:string,min:number,m:number,txt:string)=><article className="rg-kpi">
  <div className="rg-kpi-label"><i/>{rot}</div><div className="rg-kpi-value">{clock(min)}</div>
  <div className="rg-kpi-foot">{txt} · meta {Math.round(m/60)}h</div>
  <div className={`rg-progress${min>m?' tm-over':''}`}><i style={{width:`${Math.min(100,min/m*100)}%`}}/></div>
 </article>;
 const hoje=new Date();

 return <div className="tm-member">
  <Link to="/equipe" className="tm-back">← Voltar para a equipe</Link>
  <section className="tm-profile">
   <Avatar id={pessoa.id} nome={pessoa.full_name} url={pessoa.avatar_key?urls[pessoa.avatar_key]:undefined} size={84} online={pessoa.trabalhando}/>
   <div className="tm-pinfo">
    <h2>{pessoa.full_name}</h2>
    <div className="tm-psub">{pessoa.cargo||'Cargo não informado'} · {PAPEL[pessoa.role]||pessoa.role}</div>
    <div className="tm-chips"><span className={`tm-chip${pessoa.trabalhando?' ok':''}`}>{pessoa.trabalhando?'● Trabalhando agora':'○ Sem atividade agora'}</span></div>
   </div>
   <button className="rg-btn primary" type="button" onClick={()=>setCriando(true)}>
    <svg viewBox="0 0 24 24"><path d="M12 5v14M5 12h14"/></svg>Criar tarefa</button>
  </section>
  {erro&&<p className="grid-notice" style={{borderRadius:6}}>{erro}</p>}

  <section className="rg-kpis tm-kpis3">
   {card('Horas hoje',pessoa.min_hoje,meta.dia,`${WEEKDAY[hoje.getDay()]}, ${dataBR(iso(hoje))}`)}
   {card('Horas na semana',pessoa.min_semana,meta.semana,`desde ${dataBR(inicioSemana())}`)}
   {card('Horas no mês',pessoa.min_mes,meta.mes,`${MESES[hoje.getMonth()].toLowerCase()} de ${hoje.getFullYear()}`)}
  </section>

  <section className="rg-panel">
   <div className="tm-tabs" role="tablist">
    <button role="tab" aria-selected={aba==='reg'} className={aba==='reg'?'on':''} onClick={()=>setAba('reg')}>Registros</button>
    <button role="tab" aria-selected={aba==='tar'} className={aba==='tar'?'on':''} onClick={()=>setAba('tar')}>Tarefas <span>{tarefas.length}</span></button>
    <button role="tab" aria-selected={aba==='cal'} className={aba==='cal'?'on':''} onClick={()=>setAba('cal')}>Calendário</button>
   </div>
   {aba==='reg'&&<TeamDayContent db={db} pessoaId={pessoa.id}/>}
   {aba==='tar'&&<ListaTarefas tarefas={tarefas} vazio="Nenhuma tarefa ainda. Use Criar tarefa para atribuir uma." onAbrir={setAberta}
    acao={<button className="rg-btn primary" type="button" onClick={()=>setCriando(true)}><svg viewBox="0 0 24 24"><path d="M12 5v14M5 12h14"/></svg>Criar tarefa</button>}/>}
   {aba==='cal'&&<CalendarioTarefas tarefas={tarefas} onAbrir={setAberta}/>}
  </section>

  <div className={`rg-scrim${criando||aberta?' show':''}`} onMouseDown={()=>{setCriando(false);setAberta(null)}}/>
  <aside className={`rg-drawer${criando||aberta?' show':''}`} aria-hidden={!criando&&!aberta}>
   {criando&&<CriarTarefa db={db} userId={userId} pessoa={pessoa} urlFoto={pessoa.avatar_key?urls[pessoa.avatar_key]:undefined}
    onFechar={()=>setCriando(false)} onCriada={async()=>{setCriando(false);setAba('tar');await carregar()}}/>}
   {!criando&&aberta&&<TarefaDetalhe db={db} tarefa={aberta} modo="gestor" cronometroRodando={false}
    onFechar={()=>setAberta(null)} onMudou={()=>void carregar()}/>}
  </aside>
 </div>;
}

export function ListaTarefas({tarefas,vazio,onAbrir,acao}:{tarefas:Tarefa[];vazio:string;onAbrir:(t:Tarefa)=>void;acao?:ReactNode}){
 return <>
  {acao&&<div className="rg-toolbar"><span className="rg-muted">As horas registradas vêm do botão Começar que a pessoa usa no calendário.</span><span className="rg-spacer"/>{acao}</div>}
  {tarefas.length===0?<div className="rg-empty">{vazio}</div>
   :<div className="tm-tasks">{tarefas.map(t=>{const st=STATUS_TAREFA[t.status];const pct=t.estimado_min?Math.min(100,t.logado_min/t.estimado_min*100):0;
    return <button key={t.id} type="button" className="tm-task" onClick={()=>onAbrir(t)}>
     <div style={{minWidth:0}}><h4>{t.titulo}</h4>{t.descricao&&<p>{t.descricao.split('\n')[0]}</p>}
      <div className="tm-chips"><span className={`tm-chip ${st.cls}`}>{st.rotulo}</span><span className="tm-chip mono">{dataBR(t.data_inicio)} → {dataBR(t.prazo)}</span>
       {t.anexos>0&&<span className="tm-chip">📎 {t.anexos} {t.anexos===1?'anexo':'anexos'}</span>}</div></div>
     <div className="tm-hours"><b>{hhmm(t.logado_min)}</b> <span className="rg-muted">/ {hhmm(t.estimado_min)}</span><small>registrado / estimado</small>
      <div className={`rg-progress${t.logado_min>t.estimado_min?' tm-over':''}`}><i style={{width:`${pct}%`}}/></div></div>
    </button>})}</div>}
 </>;
}

/* Calendário do mês com as tarefas: no dia de início e um marcador de entrega no prazo. */
export function CalendarioTarefas({tarefas,onAbrir}:{tarefas:Tarefa[];onAbrir:(t:Tarefa)=>void}){
 const [mes,setMes]=useState(()=>{const d=new Date();return new Date(d.getFullYear(),d.getMonth(),1)});
 const hoje=iso(new Date());
 const dias=useMemo(()=>{const ini=new Date(mes);ini.setDate(1-ini.getDay());const fim=new Date(mes.getFullYear(),mes.getMonth()+1,0);fim.setDate(fim.getDate()+(6-fim.getDay()));
  const out:Date[]=[];for(const d=new Date(ini);d<=fim;d.setDate(d.getDate()+1))out.push(new Date(d));return out},[mes]);
 return <>
  <div className="rg-toolbar">
   <h3 className="tm-calh">{MESES[mes.getMonth()]} de {mes.getFullYear()}</h3>
   <span className="rg-spacer"/>
   <span className="tm-chip violet">Agendada</span><span className="tm-chip ok">Em andamento</span>
   <button className="rg-btn" type="button" onClick={()=>setMes(m=>new Date(m.getFullYear(),m.getMonth()-1,1))}>‹</button>
   <button className="rg-btn" type="button" onClick={()=>{const d=new Date();setMes(new Date(d.getFullYear(),d.getMonth(),1))}}>Hoje</button>
   <button className="rg-btn" type="button" onClick={()=>setMes(m=>new Date(m.getFullYear(),m.getMonth()+1,1))}>›</button>
  </div>
  <div className="tm-cal">
   {['Dom','Seg','Ter','Qua','Qui','Sex','Sáb'].map(w=><div key={w} className="tm-wd">{w}</div>)}
   {dias.map(d=>{const k=iso(d);
    const inicio=tarefas.filter(t=>t.data_inicio===k),entrega=tarefas.filter(t=>t.prazo===k&&t.prazo!==t.data_inicio&&t.status!=='concluida');
    return <div key={k} className={`tm-cell${d.getMonth()!==mes.getMonth()?' out':''}${k===hoje?' today':''}`}>
     <span className="tm-n">{d.getDate()}</span>
     {inicio.map(t=><TarefaChip key={t.id} t={t} onAbrir={onAbrir}/>)}
     {entrega.map(t=><button key={`e${t.id}`} type="button" className="tm-ev due" title={t.titulo} onClick={()=>onAbrir(t)}>Entrega: {t.titulo}</button>)}
    </div>})}
  </div>
 </>;
}
export function TarefaChip({t,onAbrir}:{t:Tarefa;onAbrir:(t:Tarefa)=>void}){
 return <button type="button" className={`tm-ev${t.status==='andamento'?' run':t.status==='concluida'?' done':''}`} title={t.titulo}
  onClick={ev=>{ev.stopPropagation();onAbrir(t)}}>{t.titulo}<small>{hhmm(t.estimado_min)}</small></button>;
}

/* Criar tarefa: título, descrição, arquivos de inspiração, horas estimadas,
   início e prazo. Salva a tarefa, sobe os arquivos para "tarefa-arquivos/<id>/". */
function CriarTarefa({db,userId,pessoa,urlFoto,onFechar,onCriada}:{
 db:SupabaseClient;userId:string;pessoa:Pessoa;urlFoto?:string;onFechar:()=>void;onCriada:()=>Promise<void>;
}){
 const hoje=iso(new Date());
 const [titulo,setTitulo]=useState('');
 const [descricao,setDescricao]=useState('');
 const [horas,setHoras]=useState('4');
 const [minutos,setMinutos]=useState('0');
 const [inicio,setInicio]=useState(hoje);
 const [prazo,setPrazo]=useState(hoje);
 const [arquivos,setArquivos]=useState<{file:File;preview?:string}[]>([]);
 const [arrastando,setArrastando]=useState(false);
 const [erro,setErro]=useState('');
 const [salvando,setSalvando]=useState(false);

 useEffect(()=>()=>arquivos.forEach(a=>a.preview&&URL.revokeObjectURL(a.preview)),[arquivos]);
 function adicionar(files:FileList|null){
  if(!files)return;
  const novos=Array.from(files).filter(f=>{if(f.size>20*1024*1024){setErro(`"${f.name}" passa de 20 MB.`);return false}return true})
   .map(f=>({file:f,preview:f.type.startsWith('image/')?URL.createObjectURL(f):undefined}));
  setArquivos(a=>[...a,...novos]);
 }
 const nomeSeguro=(n:string)=>n.normalize('NFD').replace(/[̀-ͯ]/g,'').replace(/[^\w.-]+/g,'_').slice(-120)||'arquivo';

 async function salvar(ev:FormEvent){
  ev.preventDefault();
  const t=titulo.trim(),est=Number(horas||0)*60+Number(minutos||0);
  if(!t){setErro('Informe o título.');return}
  if(!inicio||!prazo){setErro('Informe a data de início e o prazo.');return}
  if(prazo<inicio){setErro('O prazo não pode ser antes da data de início.');return}
  if(!(est>0)){setErro('Informe as horas estimadas.');return}
  setErro('');setSalvando(true);
  const {data,error}=await db.from('tarefas').insert({profile_id:pessoa.id,created_by:userId,titulo:t,
   descricao:descricao.trim()||null,estimado_min:est,data_inicio:inicio,prazo}).select('id').single();
  if(error||!data){setSalvando(false);setErro(error?.message||'Não foi possível criar a tarefa.');return}
  const tarefaId=(data as {id:string}).id;
  const falhas:string[]=[];
  for(const a of arquivos){
   const chave=`${tarefaId}/${crypto.randomUUID().slice(0,8)}-${nomeSeguro(a.file.name)}`;
   const up=await db.storage.from('tarefa-arquivos').upload(chave,a.file,{contentType:a.file.type||undefined});
   if(up.error){falhas.push(a.file.name);continue}
   const reg=await db.from('tarefa_anexos').insert({tarefa_id:tarefaId,storage_key:chave,nome:a.file.name,mime:a.file.type||null,tamanho:a.file.size,created_by:userId});
   if(reg.error)falhas.push(a.file.name);
  }
  setSalvando(false);
  if(falhas.length){setErro(`Tarefa criada, mas não foi possível anexar: ${falhas.join(', ')}.`);return}
  await onCriada();
 }

 return <>
  <div className="rg-drawer-head"><div className="d-eyebrow">NOVA TAREFA</div><h3>Criar tarefa</h3></div>
  <div className="tm-who">Para <Avatar id={pessoa.id} nome={pessoa.full_name} url={urlFoto} size={28}/> <b>{pessoa.full_name}</b>{pessoa.cargo?` · ${pessoa.cargo}`:''}</div>
  <form className="rg-form" onSubmit={salvar}>
   <div className="rg-form-fields">
    <label className="rg-fl"><span>Título</span>
     <input className="rg-in" maxLength={160} autoFocus value={titulo} onChange={ev=>setTitulo(ev.target.value)} placeholder="Ex.: Fechamento ECF 2025 — Grupo Alfa"/></label>
    <label className="rg-fl"><span>Descrição <i>· o que precisa ser feito</i></span>
     <textarea className="rg-in tm-textarea" maxLength={4000} value={descricao} onChange={ev=>setDescricao(ev.target.value)} placeholder="Detalhes, critérios de pronto, links…"/></label>
    <div className="rg-fl"><span>Arquivos de inspiração <i>· imagens, PDFs, planilhas (até 20 MB cada)</i></span>
     <label className={`tm-drop${arrastando?' over':''}`}
      onDragOver={ev=>{ev.preventDefault();setArrastando(true)}} onDragLeave={()=>setArrastando(false)}
      onDrop={ev=>{ev.preventDefault();setArrastando(false);adicionar(ev.dataTransfer.files)}}>
      <svg viewBox="0 0 24 24"><path d="M12 16V4m0 0-4 4m4-4 4 4M4 16v3a1 1 0 0 0 1 1h14a1 1 0 0 0 1-1v-3"/></svg>
      Arraste arquivos aqui ou <b>clique para anexar</b>
      <input type="file" multiple hidden onChange={ev=>{adicionar(ev.target.files);ev.target.value=''}}/>
     </label>
     {arquivos.length>0&&<div className="tm-files">{arquivos.map((a,i)=><div key={i} className="tm-file" title={a.file.name}>
      {a.preview?<img src={a.preview} alt=""/>:<span><b>{(a.file.name.split('.').pop()||'').toUpperCase()}</b>{a.file.name}</span>}
      <button type="button" className="tm-x" aria-label={`Remover ${a.file.name}`} onClick={()=>setArquivos(l=>l.filter((_,j)=>j!==i))}>×</button>
     </div>)}</div>}
    </div>
    <div className="rg-form-row">
     <label className="rg-fl"><span>Horas estimadas</span><input className="rg-in" type="number" min="0" max="999" value={horas} onChange={ev=>setHoras(ev.target.value)}/></label>
     <label className="rg-fl"><span>Minutos</span><input className="rg-in" type="number" min="0" max="59" step="5" value={minutos} onChange={ev=>setMinutos(ev.target.value)}/></label>
    </div>
    <div className="rg-form-row">
     <label className="rg-fl"><span>Data de início</span><input className="rg-in" type="date" value={inicio} onChange={ev=>setInicio(ev.target.value)}/></label>
     <label className="rg-fl"><span>Prazo</span><input className="rg-in" type="date" value={prazo} min={inicio} onChange={ev=>setPrazo(ev.target.value)}/></label>
    </div>
    <p className="rg-form-note">Ao salvar, a tarefa aparece no calendário de {pessoa.full_name.split(' ')[0]} como tarefa agendada na data de início.</p>
    {erro&&<p className="grid-notice" style={{borderRadius:6,margin:0}}>{erro}</p>}
   </div>
   <div className="rg-drawer-actions">
    <button className="rg-btn lg" type="button" onClick={onFechar}>Cancelar</button>
    <button className="rg-btn lg primary" type="submit" disabled={salvando}>{salvando?'Salvando…':'Salvar tarefa'}</button>
   </div>
  </form>
 </>;
}
