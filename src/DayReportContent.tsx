import {useEffect,useState} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {CORTE_BLOCO_SEGUNDOS,intervalosSemAtividade,metricasDoDia,type MetricasDoDia,type Segmento,type Registro,type Pausa,type AtividadeV1} from './dayMetrics';
import {resumoDoDia,duracao} from './daySummary';

/* Dados brutos do dia; toda a aritmética fica em dayMetrics e todo o texto do
   resumo em daySummary. Aqui só se busca e se desenha. */
type Dados={segmentos:Segmento[];registros:Registro[];pausas:Pausa[];atividadesV1:AtividadeV1[]};
const HORA_MS=3600000;
const hora=(iso:string)=>new Intl.DateTimeFormat('pt-BR',{hour:'2-digit',minute:'2-digit',hour12:false,timeZone:'America/Sao_Paulo'}).format(new Date(iso));
const pct=(x:number)=>`${Math.round(x*100)}%`;
const plural=(n:number,um:string,varios:string)=>`${n} ${n===1?um:varios}`;
const diaPorExtenso=(day:string)=>{
 const t=new Date(`${day}T12:00:00`).toLocaleDateString('pt-BR',{weekday:'long',day:'numeric',month:'long'}).replace('-feira','').replace(',','');
 const [semana,...resto]=t.split(' ');
 return `${semana.charAt(0).toLocaleUpperCase('pt-BR')}${semana.slice(1)}, ${resto.join(' ')}`;
};

/* Eixo da linha do tempo: a janela arredondada para hora cheia nas pontas
   (America/Sao_Paulo tem offset de horas inteiras, então o piso em UTC serve). */
function eixoDaJanela(janela:{inicio:string;fim:string}){
 const ini=Math.floor(Date.parse(janela.inicio)/HORA_MS)*HORA_MS;
 let fim=Math.ceil(Date.parse(janela.fim)/HORA_MS)*HORA_MS;
 if(fim<=ini)fim=ini+HORA_MS;
 const horas=(fim-ini)/HORA_MS,passo=Math.max(1,Math.ceil(horas/6));
 const marcas:number[]=[];
 for(let h=0;h<=horas;h+=passo)marcas.push(ini+h*HORA_MS);
 if(marcas[marcas.length-1]!==fim&&horas-(marcas[marcas.length-1]-ini)/HORA_MS>=passo/2)marcas.push(fim);
 return {ini,fim,total:fim-ini,marcas};
}
const pos=(ms:number,eixo:{ini:number;total:number})=>Math.min(100,Math.max(0,(ms-eixo.ini)/eixo.total*100));

function LinhaDoTempo({m,pausas}:{m:MetricasDoDia;pausas:Pausa[]}){
 if(!m.janela)return null;
 const eixo=eixoDaJanela(m.janela);
 const limite=Math.min(Date.now(),eixo.fim);
 const faixasPausa=pausas.map(p=>[Math.max(Date.parse(p.started_at),eixo.ini),Math.min(p.ended_at?Date.parse(p.ended_at):limite,eixo.fim)] as [number,number]).filter(([a,b])=>b>a);
 return <div className="dr-card dr-grow">
  <h2 className="dr-card-title">Como o dia se distribuiu</h2>
  <div className="dr-timeline">
   <div className="dr-ticks" aria-hidden="true">{eixo.marcas.map(t=><span key={t}>{hora(new Date(t).toISOString())}</span>)}</div>
   <div className="dr-track" role="img" aria-label={`Linha do tempo de ${hora(m.janela.inicio)} a ${hora(m.janela.fim)}: ${plural(m.blocos.length,'bloco contínuo de atividade','blocos contínuos de atividade')}.`}>
    {/* Fundo "sem atividade" só dentro da janela real (primeira à última captura);
        as pontas arredondadas para a hora cheia ficam neutras. */}
    {(()=>{const a=pos(Date.parse(m.janela.inicio),eixo),z=pos(Date.parse(m.janela.fim),eixo);return <i className="dr-window" style={{left:`${a}%`,width:`${Math.max(0,z-a)}%`}}/>})()}
    {m.blocos.map(b=>{
     const a=pos(Date.parse(b.inicio),eixo),z=pos(Date.parse(b.fim),eixo);
     return <i key={b.inicio} className="dr-block" title={`${hora(b.inicio)}–${hora(b.fim)} · ${duracao(b.segundos)}`} style={{left:`${a}%`,width:`${Math.max(.35,z-a)}%`}}/>;
    })}
    {faixasPausa.map(([ini,fim])=>{
     const a=pos(ini,eixo),z=pos(fim,eixo);
     return <i key={`p${ini}`} className="dr-block is-pause" title={`Pausa do agente · ${duracao((fim-ini)/1000)}`} style={{left:`${a}%`,width:`${Math.max(.35,z-a)}%`}}/>;
    })}
   </div>
   <div className="dr-legend">
    <span><i className="dr-swatch"/>Atividade detectada</span>
    <span><i className="dr-swatch is-idle"/>Sem atividade</span>
    {faixasPausa.length>0&&<span><i className="dr-swatch is-pause"/>Pausa do agente</span>}
   </div>
  </div>
  <div className="dr-facts">
   <div><span>Primeira captura</span><strong>{hora(m.janela.inicio)}</strong></div>
   <div><span>Última captura</span><strong>{hora(m.janela.fim)}</strong></div>
   <div><span>Pausas do agente</span><strong>{m.pausas.quantidade>0?`${m.pausas.quantidade} · ${duracao(m.pausas.segundos)}`:'Nenhuma'}</strong></div>
  </div>
 </div>;
}

function Foco({m}:{m:MetricasDoDia}){
 const f=m.foco;
 if(!f||f.segundos<=0)return null;
 return <div className="dr-card dr-side is-focus">
  <h2 className="dr-card-title is-accent">Maior foco do dia</h2>
  <div className="dr-big">{duracao(f.segundos)}</div>
  <div className="dr-focus-name">{f.rotulo}</div>
  <div className="dr-focus-range">{hora(f.inicio)} → {hora(f.fim)}</div>
  <p className="dr-note">O trecho mais longo dentro de um mesmo contexto, aceitando intervalos de até {Math.round(CORTE_BLOCO_SEGUNDOS/60)} minutos.{f.totalNoDia>f.segundos&&<> No dia todo esse contexto somou <strong>{duracao(f.totalNoDia)}</strong>.</>}</p>
  {m.contextosDistintos>0&&<div className="dr-card-foot">Trocou de contexto <strong>{plural(m.trocas,'vez','vezes')}</strong> entre {plural(m.contextosDistintos,'contexto','contextos diferentes')}.</div>}
 </div>;
}

function Metricas({m}:{m:MetricasDoDia}){
 const cartoes:{rotulo:string;valor:string;nota:string;destaque?:'accent'|'warn'}[]=[];
 if(m.janela)cartoes.push({rotulo:'Agente começou',valor:hora(m.janela.inicio),nota:'Primeira atividade capturada no dia.'});
 if(m.janela)cartoes.push({rotulo:'Tempo detectado',valor:duracao(m.detectadoSegundos),nota:'Soma do tempo ativo medido pelo agente.'});
 if(m.registradoSegundos>0||m.janela){
  cartoes.push({rotulo:'Tempo registrado',valor:m.registradoSegundos>0?duracao(m.registradoSegundos):'—',destaque:'accent',
   nota:m.registradoSegundos<=0?'Nenhum registro aprovado neste dia.':m.aproveitamento!==null?(m.registradoSegundos>m.detectadoSegundos?'Mais que o detectado pelo agente.':`${pct(m.aproveitamento)} do detectado já tem destino.`):'Apontamentos aprovados do dia.'});
 }
 if(m.foraDeAtividadeSegundos!==null&&m.janela)cartoes.push({rotulo:'Fora de atividade',valor:duracao(m.foraDeAtividadeSegundos),destaque:'warn',nota:`Dentro da janela ${hora(m.janela.inicio)}–${hora(m.janela.fim)}, sem atividade.`});
 if(!cartoes.length)return null;
 return <section aria-label="Números do dia" className="dr-metrics">
  {cartoes.map(c=><div key={c.rotulo} className={`dr-card dr-metric${c.destaque?` is-${c.destaque}`:''}`}>
   <span className="dr-metric-label">{c.rotulo}</span><strong>{c.valor}</strong><small>{c.nota}</small>
  </div>)}
 </section>;
}

function OndeFoi({m}:{m:MetricasDoDia}){
 const lista=m.contextos.filter(c=>c.segundos>0).slice(0,6);
 if(!lista.length)return null;
 const topo=lista[0].segundos;
 return <div className="dr-card dr-grow">
  <h2 className="dr-card-title">Onde o tempo foi</h2>
  <div className="dr-bars">
   {lista.map((c,i)=><div key={c.contextKey} className="dr-bar-row">
    <div><span className="dr-bar-name" title={c.rotulo}>{c.rotulo}</span><span className="dr-bar-time">{duracao(c.segundos)}</span></div>
    <div className="dr-meter"><div className={i===0?'is-top':''} style={{width:`${c.segundos/topo*100}%`}}/></div>
   </div>)}
  </div>
 </div>;
}

function DetectadoRegistrado({m}:{m:MetricasDoDia}){
 if(m.detectadoSegundos<=0)return null;
 const maior=Math.max(m.detectadoSegundos,m.registradoSegundos);
 return <div className="dr-card dr-side">
  <h2 className="dr-card-title">Detectado × registrado</h2>
  <div className="dr-compare">
   <div className="dr-compare-row"><span>Detectado</span><strong>{duracao(m.detectadoSegundos)}</strong></div>
   <div className="dr-meter is-thick"><div className="is-base" style={{width:`${m.detectadoSegundos/maior*100}%`}}/></div>
   <div className="dr-compare-row"><span>Registrado</span><strong className="is-accent">{duracao(m.registradoSegundos)}</strong></div>
   <div className="dr-meter is-thick"><div className="is-top" style={{width:`${m.registradoSegundos/maior*100}%`}}/></div>
  </div>
  {m.semDestinoSegundos>0&&<div className="dr-pending">
   <strong>{duracao(m.semDestinoSegundos)} ainda sem destino</strong>
   <p>Tempo detectado que não entrou em nenhum registro. Pode estar em trechos curtos demais para a tela de Registros listar.</p>
  </div>}
 </div>;
}

function Destinos({m}:{m:MetricasDoDia}){
 if(!m.destinos.length)return null;
 return <section className="dr-card" aria-label="Tempo registrado por destino">
  <h2 className="dr-card-title">Tempo registrado por destino</h2>
  <div className="dr-table-wrap"><table className="dr-table">
   <thead><tr><th scope="col">Destino</th><th scope="col">Registros</th><th scope="col">Tempo</th><th scope="col">Participação</th></tr></thead>
   <tbody>{m.destinos.map(d=><tr key={d.nome}><td>{d.nome}</td><td>{plural(d.registros,'registro','registros')}</td><td>{duracao(d.segundos)}</td><td>{pct(d.parte)}</td></tr>)}</tbody>
  </table></div>
 </section>;
}

export function DayReportContent({db,userId,day}:{db:SupabaseClient;userId:string;day:string}){
 const [dados,setDados]=useState<Dados|null>(null),[error,setError]=useState(false);
 useEffect(()=>{
  let live=true;setDados(null);setError(false);
  const nextDate=new Date(`${day}T12:00:00`);nextDate.setDate(nextDate.getDate()+1);
  const nextDay=[nextDate.getFullYear(),String(nextDate.getMonth()+1).padStart(2,'0'),String(nextDate.getDate()).padStart(2,'0')].join('-');
  const inicio=new Date(`${day}T00:00:00-03:00`).toISOString(),fim=new Date(`${nextDay}T00:00:00-03:00`).toISOString();
  Promise.all([
   db.from('activity_capture_segments').select('raw_start_at,raw_end_at,accounted_seconds,context_key,context_label').eq('profile_id',userId).gte('raw_start_at',inicio).lt('raw_start_at',fim).order('raw_start_at').limit(5000),
   db.from('apontamentos').select('horas_gastas,status,approval_status,tipo,projetos(nome),clientes(nome)').eq('profile_id',userId).eq('data',day),
   db.from('capture_pauses').select('started_at,ended_at').eq('profile_id',userId).lt('started_at',fim).or(`ended_at.is.null,ended_at.gt.${inicio}`),
   // Só pesa quando o dia não tem segmentos (dia só V1); dayMetrics ignora quando há segmentos.
   db.from('activity_daily').select('context_key,context_label,review_label,first_seen_at,last_seen_at,detected_seconds').eq('profile_id',userId).eq('day',day),
   // Minuto a minuto da V1 (activity_capture_segments não existe pra esse dia):
   // dá a mesma granularidade da V2 pra "Como o dia se distribuiu" e "Maior
   // foco do dia" também funcionarem num dia sem nenhuma captura V2.
   db.from('activity_minute_segments').select('context_key,raw_start_at,raw_end_at,accounted_seconds').eq('profile_id',userId).gte('raw_start_at',inicio).lt('raw_start_at',fim).order('raw_start_at').limit(20000),
  ]).then(([segmentos,registros,pausas,v1,minutos])=>{
   if(!live)return;
   if(segmentos.error||registros.error||pausas.error||v1.error||minutos.error){setError(true);return}
   const v1Rows=(v1.data||[]) as (AtividadeV1&{context_key:string;context_label:string;review_label:string|null})[];
   let segmentosFinal=(segmentos.data||[]) as Segmento[];
   if(segmentosFinal.length===0&&(minutos.data||[]).length>0){
    const rotuloPorContexto=new Map(v1Rows.map(a=>[a.context_key,a.review_label||a.context_label]));
    segmentosFinal=(minutos.data as {context_key:string;raw_start_at:string;raw_end_at:string;accounted_seconds:number}[])
     .map(s=>({...s,context_label:rotuloPorContexto.get(s.context_key)||s.context_key}));
   }
   setDados({
    segmentos:segmentosFinal,
    registros:(registros.data||[]) as unknown as Registro[],
    pausas:(pausas.data||[]) as Pausa[],
    atividadesV1:v1Rows,
   });
  }).catch(()=>{if(live)setError(true)});
  return()=>{live=false};
 },[db,userId,day]);

 if(error)return <p className="dr-state" role="alert">Não foi possível carregar o relatório deste dia.</p>;
 if(!dados)return <p className="dr-state" role="status">Carregando o relatório…</p>;

 const agora=new Date();
 const m=metricasDoDia({...dados,agora});
 const resumo=resumoDoDia(m);
 const intervalos=intervalosSemAtividade(dados.segmentos,dados.pausas,day,agora,600);
 const frasesResumo=m.foraDeAtividadeSegundos&&m.foraDeAtividadeSegundos>0?resumo.slice(0,-1):resumo;
 const vazio=!m.janela&&m.registradoSegundos<=0&&m.destinos.length===0;
 return <div className="dr-report">
  <header className="dr-head">
   <span className="dr-eyebrow">Relatório do dia</span>
   <h1>{diaPorExtenso(day)}</h1>
   {m.janela&&<p>O agente registrou das <strong>{hora(m.janela.inicio)}</strong> às <strong>{hora(m.janela.fim)}</strong> — uma janela de {duracao(m.janela.segundos)}.</p>}
  </header>
  {vazio?<p className="dr-state">Sem captura nem registros aprovados neste dia.</p>:<>
   <Metricas m={m}/>
   {resumo.length>0&&<section className="dr-card dr-summary" aria-label="Resumo do dia">
    <div className="dr-summary-copy">
     <h2 className="dr-card-title is-accent">Resumo do dia</h2>
     {frasesResumo.map(frase=><p key={frase}>{frase}</p>)}
    </div>
    <div className="dr-summary-idle">
     <div className="dr-summary-idle-head"><h3>Fora de atividade · +10 min</h3><span>07:30–17:48 · entre capturas</span></div>
     {intervalos.length>0?<>
      <ol className="dr-idle-list">{intervalos.slice(0,4).map(intervalo=><li key={intervalo.inicio}><time>{hora(intervalo.inicio)}–{hora(intervalo.fim)}</time><span>{duracao(intervalo.segundos)}</span></li>)}</ol>
      {intervalos.length>4&&<details className="dr-idle-more"><summary>Ver mais {intervalos.length-4} intervalos</summary><ol className="dr-idle-list">{intervalos.slice(4).map(intervalo=><li key={intervalo.inicio}><time>{hora(intervalo.inicio)}–{hora(intervalo.fim)}</time><span>{duracao(intervalo.segundos)}</span></li>)}</ol></details>}
     </>:<p className="dr-idle-empty">{dados.segmentos.length?'Nenhum intervalo acima de 10 minutos.':'Sem captura detalhada para mostrar horários.'}</p>}
    </div>
   </section>}
   {dados.segmentos.length>0&&<section className="dr-row"><LinhaDoTempo m={m} pausas={dados.pausas}/><Foco m={m}/></section>}
   {(m.contextos.some(c=>c.segundos>0)||m.detectadoSegundos>0)&&<section className="dr-row"><OndeFoi m={m}/><DetectadoRegistrado m={m}/></section>}
   <Destinos m={m}/>
  </>}
 </div>;
}
