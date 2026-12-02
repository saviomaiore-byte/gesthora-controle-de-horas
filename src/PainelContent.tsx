import {useCallback,useEffect,useMemo,useState} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {MetricCard} from './DashboardLayout';

type Status='pendente'|'em_execucao'|'concluido'|'cancelado';
const STATUS_LABELS:Record<Status,string>={pendente:'Pendente',em_execucao:'Em execução',concluido:'Concluído',cancelado:'Cancelado'};
const STATUS_LIST:Status[]=['pendente','em_execucao','concluido','cancelado'];

type Linha={
 evento_id:string;cliente_id:string;cliente_nome:string;
 tipo_obrigacao_id:string;tipo_nome:string;
 responsavel_id:string;responsavel_nome:string;
 status:Status;vencimento:string|null;
 tracking_count:number;total_horas:number;dias_atraso:number;
 atrasado:boolean;vencendo_hoje:boolean;sem_apontamento:boolean;
};
type Ref={id:string;nome:string};
type Pessoa={id:string;full_name:string};

const iso=(d:Date)=>[d.getFullYear(),String(d.getMonth()+1).padStart(2,'0'),String(d.getDate()).padStart(2,'0')].join('-');

function flagsDe(l:Linha):string{
 return [l.atrasado&&'Atrasado',l.vencendo_hoje&&'Vence hoje',l.sem_apontamento&&'Sem apontamento'].filter(Boolean).join(', ');
}

function csvCell(v:string):string{
 // Evita injeção de fórmula: Excel/Sheets interpretam uma célula começando com
 // =,+,-,@ como fórmula mesmo dentro de aspas, e cliente_nome/tipo_nome são texto
 // livre digitado por qualquer usuário ativo.
 const segura=/^[=+\-@]/.test(v)?`'${v}`:v;
 return `"${segura.replace(/"/g,'""')}"`;
}

export function PainelContent({db,userId}:{db:SupabaseClient;userId:string}){
 void userId;
 const [linhas,setLinhas]=useState<Linha[]>([]);
 const [loading,setLoading]=useState(true);
 const [erro,setErro]=useState('');
 const [filtroCliente,setFiltroCliente]=useState('');
 const [filtroTipo,setFiltroTipo]=useState('');
 const [filtroResponsavel,setFiltroResponsavel]=useState('');
 const [filtroStatus,setFiltroStatus]=useState('');
 const [soAtrasados,setSoAtrasados]=useState(false);
 const [soVencendoHoje,setSoVencendoHoje]=useState(false);
 const [soSemApontamento,setSoSemApontamento]=useState(false);

 const load=useCallback(async()=>{
  setLoading(true);
  const {data,error}=await db.from('vw_painel_obrigacoes').select('*');
  if(error){setErro(error.message)}else{setLinhas((data||[]) as Linha[])}
  setLoading(false);
 },[db]);

 useEffect(()=>{void load()},[load]);

 const clientes=useMemo(()=>{
  const m=new Map<string,string>();
  linhas.forEach(l=>m.set(l.cliente_id,l.cliente_nome));
  return Array.from(m,([id,nome])=>({id,nome})).sort((a,b)=>a.nome.localeCompare(b.nome)) as Ref[];
 },[linhas]);
 const tipos=useMemo(()=>{
  const m=new Map<string,string>();
  linhas.forEach(l=>m.set(l.tipo_obrigacao_id,l.tipo_nome));
  return Array.from(m,([id,nome])=>({id,nome})).sort((a,b)=>a.nome.localeCompare(b.nome)) as Ref[];
 },[linhas]);
 const pessoas=useMemo(()=>{
  const m=new Map<string,string>();
  linhas.forEach(l=>m.set(l.responsavel_id,l.responsavel_nome));
  return Array.from(m,([id,full_name])=>({id,full_name})).sort((a,b)=>a.full_name.localeCompare(b.full_name)) as Pessoa[];
 },[linhas]);

 const visiveis=useMemo(()=>linhas.filter(l=>
  (!filtroCliente||l.cliente_id===filtroCliente)&&
  (!filtroTipo||l.tipo_obrigacao_id===filtroTipo)&&
  (!filtroResponsavel||l.responsavel_id===filtroResponsavel)&&
  (!filtroStatus||l.status===filtroStatus)&&
  (!soAtrasados||l.atrasado)&&
  (!soVencendoHoje||l.vencendo_hoje)&&
  (!soSemApontamento||l.sem_apontamento)
 ).sort((a,b)=>Number(b.dias_atraso)-Number(a.dias_atraso)||(a.vencimento||'9999-99-99').localeCompare(b.vencimento||'9999-99-99')),
 [linhas,filtroCliente,filtroTipo,filtroResponsavel,filtroStatus,soAtrasados,soVencendoHoje,soSemApontamento]);

 const kpis=useMemo(()=>({
  vencendoHoje:visiveis.filter(l=>l.vencendo_hoje).length,
  atrasados:visiveis.filter(l=>l.atrasado).length,
  semApontamento:visiveis.filter(l=>l.sem_apontamento).length,
  horas:visiveis.reduce((s,l)=>s+Number(l.total_horas||0),0),
 }),[visiveis]);

 const distribuicao=useMemo(()=>{
  const porResponsavel=new Map<string,{id:string;nome:string;total:number;atrasados:number;vencendoHoje:number;semApontamento:number;horas:number}>();
  visiveis.forEach(l=>{
   const atual=porResponsavel.get(l.responsavel_id)||{id:l.responsavel_id,nome:l.responsavel_nome,total:0,atrasados:0,vencendoHoje:0,semApontamento:0,horas:0};
   atual.total+=1;
   if(l.atrasado)atual.atrasados+=1;
   if(l.vencendo_hoje)atual.vencendoHoje+=1;
   if(l.sem_apontamento)atual.semApontamento+=1;
   atual.horas+=Number(l.total_horas||0);
   porResponsavel.set(l.responsavel_id,atual);
  });
  return Array.from(porResponsavel.values()).sort((a,b)=>b.total-a.total);
 },[visiveis]);

 function exportarCsv(){
  const linhasCsv=visiveis.slice(0,1000);
  const cabecalho=['Evento','Cliente','Obrigação','Responsável','Status','Vencimento','Horas','Apontamentos','Dias de atraso','Flags'];
  const corpo=linhasCsv.map(l=>[
   l.evento_id,l.cliente_nome,l.tipo_nome,l.responsavel_nome,STATUS_LABELS[l.status],
   l.vencimento?new Date(l.vencimento+'T00:00:00').toLocaleDateString('pt-BR'):'',
   Number(l.total_horas).toFixed(2).replace('.',','),String(l.tracking_count),String(l.dias_atraso),flagsDe(l),
  ].map(csvCell).join(';'));
  const csv='﻿'+[cabecalho.map(csvCell).join(';'),...corpo].join('\r\n');
  const blob=new Blob([csv],{type:'text/csv;charset=utf-8;'});
  const url=URL.createObjectURL(blob);
  const a=document.createElement('a');
  a.href=url;a.download=`painel_obrigacoes_${iso(new Date())}.csv`;a.click();
  URL.revokeObjectURL(url);
 }

 return <>
  {erro&&<p className="grid-notice" style={{borderRadius:6}}>{erro}</p>}

  <div className="d-grid d-metrics">
   <MetricCard icon="review" label="Vencendo hoje" value={String(kpis.vencendoHoje)} detail="Status aberto, vence hoje"/>
   <MetricCard icon="clock" label="Atrasados" value={String(kpis.atrasados)} detail="Status aberto, vencimento passado"/>
   <MetricCard icon="trend" label="Sem apontamento" value={String(kpis.semApontamento)} detail="Nenhum registro de horas"/>
   <MetricCard icon="clock" label="Horas lançadas" value={kpis.horas.toFixed(2)} detail="Soma dos apontamentos finalizados"/>
  </div>

  <section className="d-card d-pad" style={{marginTop:16}}>
   <div className="d-panelhead">
    <h2>Eventos críticos</h2>
    <small>{loading?'CARREGANDO':`${visiveis.length} DE ${linhas.length}`}</small>
   </div>
   <div className="d-refform" style={{marginBottom:12}}>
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
    <select className="d-input" value={filtroStatus} onChange={ev=>setFiltroStatus(ev.target.value)}>
     <option value="">Todos os status</option>
     {STATUS_LIST.map(s=><option key={s} value={s}>{STATUS_LABELS[s]}</option>)}
    </select>
   </div>
   <div style={{display:'flex',gap:16,flexWrap:'wrap',alignItems:'center',marginBottom:12,fontSize:11}}>
    <label><input type="checkbox" checked={soAtrasados} onChange={ev=>setSoAtrasados(ev.target.checked)}/> Só atrasados</label>
    <label><input type="checkbox" checked={soVencendoHoje} onChange={ev=>setSoVencendoHoje(ev.target.checked)}/> Só vencendo hoje</label>
    <label><input type="checkbox" checked={soSemApontamento} onChange={ev=>setSoSemApontamento(ev.target.checked)}/> Só sem apontamento</label>
    <button className="d-btn ghost" onClick={exportarCsv} disabled={visiveis.length===0} style={{marginLeft:'auto'}}>Exportar CSV</button>
   </div>
   {loading
    ?<p style={{color:'var(--muted)',fontSize:11,padding:'14px 0'}}>Carregando…</p>
    :visiveis.length===0
    ?<p style={{color:'var(--muted)',fontSize:11,padding:'14px 0'}}>Nenhum evento encontrado.</p>
    :visiveis.map(l=><div className="d-line" key={l.evento_id}>
      <div>
       <b>{l.cliente_nome} · {l.tipo_nome}</b>
       <small>{STATUS_LABELS[l.status]} · Responsável: {l.responsavel_nome}
        {l.vencimento?` · Vence em ${new Date(l.vencimento+'T00:00:00').toLocaleDateString('pt-BR')}`:''}
        {flagsDe(l)?` · ${flagsDe(l)}`:''}</small>
      </div>
      <span className="d-duration">{Number(l.total_horas).toFixed(2)}h</span>
     </div>)}
  </section>

  <section className="d-card d-pad" style={{marginTop:16}}>
   <div className="d-panelhead"><h2>Distribuição por responsável</h2></div>
   {distribuicao.length===0
    ?<p style={{color:'var(--muted)',fontSize:11,padding:'14px 0'}}>Sem dados.</p>
    :distribuicao.map(d=><div className="d-line" key={d.id}>
      <div>
       <b>{d.nome}</b>
       <small>{d.total} eventos · {d.atrasados} atrasados · {d.vencendoHoje} vencendo hoje · {d.semApontamento} sem apontamento</small>
      </div>
      <span className="d-duration">{d.horas.toFixed(2)}h</span>
     </div>)}
  </section>
 </>;
}
