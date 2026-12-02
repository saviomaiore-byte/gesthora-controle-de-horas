import {useEffect,useMemo,useRef,useState} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {KOMUNIC,decidir,nomeDaChave,resumir} from './productivity';
import type {Classe,Item,Tempo} from './productivity';
import {telasDoKomunic} from './komunic';
import type {LinhaUrl,Tela} from './komunic';
import {dividir,porChave,porUrl,total} from './operation';
import type {Divisao,LinhaOperacao} from './operation';
import './productivity.css';

/* Produtividade do Início: um item discreto na linha de informações; barra, tempos
   e classificação ficam no painel. Só a própria pessoa vê (RLS de productivity_rules). */
const dur=(s:number)=>{const m=Math.floor(s/60),h=Math.floor(m/60);return h?`${h}h ${String(m%60).padStart(2,'0')}`:`${m}min`};
const OPCOES:[Classe,string][]=[['produtivo','Produtivo'],['neutro','Neutro'],['improdutivo','Não produtivo']];
const ORIGEM={regra:'escolha sua',projeto:'tem projeto ou cliente',sugestao:'sugestão do sistema'} as const;

export function ProductivityMeter({db,userId,day,tempos,comProjeto}:{db:SupabaseClient;userId:string;day:string;tempos:Tempo[];comProjeto:Set<string>}){
 const [regras,setRegras]=useState<Map<string,Classe>|null>(null);
 const [erro,setErro]=useState('');
 const [aberto,setAberto]=useState(false);
 const [telas,setTelas]=useState<Tela[]>([]);
 const [operacao,setOperacao]=useState<LinhaOperacao[]>([]);
 const [salvando,setSalvando]=useState<string|null>(null);
 const fechar=useRef<HTMLButtonElement>(null),abrir=useRef<HTMLButtonElement>(null);

 useEffect(()=>{
  let live=true;
  void db.from('productivity_rules').select('chave,classe').eq('profile_id',userId).then(({data,error})=>{
   if(!live)return;
   if(error){setErro('Suas classificações não carregaram; o termômetro usa só as sugestões.');setRegras(new Map());return}
   setRegras(new Map(((data||[]) as {chave:string;classe:Classe}[]).map(r=>[r.chave,r.classe])));
  });
  return()=>{live=false};
 },[db,userId]);
 useEffect(()=>{
  if(!aberto)return;
  fechar.current?.focus();
  const tecla=(e:KeyboardEvent)=>{if(e.key==='Escape')setAberto(false)};
  document.addEventListener('keydown',tecla);
  return()=>{document.removeEventListener('keydown',tecla);abrir.current?.focus()};
 },[aberto]);

 /* Tempo por tela do Komunic, só com o painel aberto. Sem isso o painel segue útil. */
 useEffect(()=>{
  setTelas([]);setOperacao([]);
  if(!aberto)return;
  let live=true;
  void db.from('activity_daily_urls').select('source_url,active_seconds').eq('profile_id',userId).eq('day',day).eq('context_key',KOMUNIC)
   .then(({data,error})=>{if(live&&!error)setTelas(telasDoKomunic((data||[]) as LinhaUrl[]))});
  void db.from('activity_operation_daily').select('context_key,source_url,measured_seconds,operated_seconds').eq('profile_id',userId).eq('day',day)
   .then(({data,error})=>{if(live&&!error)setOperacao((data||[]) as LinhaOperacao[])});
  return()=>{live=false};
 },[aberto,db,userId,day]);

 const medidas=useMemo(()=>({chave:porChave(operacao),url:porUrl(operacao),dia:total(operacao)}),[operacao]);
 const r=useMemo(()=>regras&&resumir(tempos,regras,comProjeto),[tempos,regras,comProjeto]);
 if(!r||r.total<60)return null;

 async function classificar(chave:string,classe:Classe|null){
  setSalvando(chave);setErro('');
  const {error}=classe
   ?await db.from('productivity_rules').upsert({profile_id:userId,chave,classe},{onConflict:'profile_id,chave'})
   :await db.from('productivity_rules').delete().eq('profile_id',userId).eq('chave',chave);
  setSalvando(null);
  if(error){setErro('Não foi possível salvar a classificação. Tente de novo.');return}
  setRegras(m=>{const n=new Map(m);if(classe)n.set(chave,classe);else n.delete(chave);return n});
 }
 const partes:[string,string,number][]=[['produtivo','Produtivo',r.produtivo],['neutro','Neutro',r.neutro],['improdutivo','Não produtivo',r.improdutivo],['classificar','A classificar',r.aClassificar]];
 const visiveis=r.itens.filter(i=>i.segundos>=60);
 const operando=(d:Divisao|null)=>d&&<small className="pm-oper">{dur(d.operando)} operando · {dur(d.visualizando)} visualizando{d.parcial?' (só o tempo medido)':''}</small>;
 const linha=(i:Item)=>{
  const propria=regras!.has(i.chave);
  return <li key={i.chave} className="pm-item">
   <div className="pm-item-t"><b>{nomeDaChave(i.chave)}</b><span>{dur(i.segundos)}</span></div>
   <small>{i.origem?ORIGEM[i.origem]:'a classificar'}{i.segundosProjeto>=60?` · ${dur(i.segundosProjeto)} em projeto ou cliente, já produtivo`:''}</small>
   {operando(dividir(i.segundos,medidas.chave.get(i.chave)))}
   {i.chave===KOMUNIC&&telas.length>0&&<ul className="pm-telas" aria-label="Tempo por tela do Komunic">{telas.map(t=><li key={t.url}><span>{t.nome}{operando(dividir(t.segundos,medidas.url.get(t.url)))}</span><span>{t.segundos<60?'menos de 1min':dur(t.segundos)}</span></li>)}</ul>}
   <div className="pm-opts" role="group" aria-label={`Classificar ${nomeDaChave(i.chave)}`}>
    {OPCOES.map(([c,l])=><button key={c} type="button" className={`pm-opt ${c}${i.classe===c?' on':''}`} aria-pressed={i.classe===c} disabled={salvando!==null} onClick={()=>void classificar(i.chave,c)}>{l}</button>)}
    {propria&&<button type="button" className="pm-undo" disabled={salvando!==null} onClick={()=>void classificar(i.chave,null)}>{decidir(i.chave,new Map(),false).classe?'Voltar à sugestão':'Limpar'}</button>}
   </div>
  </li>;
 };
 const nota=r.nota!==null?`${r.nota}%`:'classificar';
 return <div className="pm">
  <button ref={abrir} type="button" className={`o-chip pm-chip${r.nota===null||erro?' warn':''}`} onClick={()=>setAberto(true)} title={erro||'Ver e ajustar a produtividade do dia'} aria-label={`Produtividade: ${nota}. Ver e ajustar`}>Produtividade <b>{nota}</b></button>
  <div className={`rg-scrim${aberto?' show':''}`} onClick={()=>setAberto(false)}/>
  <aside className={`rg-drawer${aberto?' show':''}`} role="dialog" aria-modal="true" aria-label="Classificar atividades" aria-hidden={!aberto}>
   {aberto&&<>
    <div className="rg-drawer-head"><span className="d-eyebrow">Produtividade</span><h3>O que conta como produtivo?</h3>
     <p className="pm-note">Sua escolha vale para todos os dias. Só você vê.</p></div>
    <div className="pm-resumo">
     <header><span>Produtividade do dia</span>{r.nota!==null?<strong>{r.nota}%</strong>:<em>Classifique para ver a nota</em>}</header>
     <div className="pm-bar" aria-hidden="true">{partes.filter(p=>p[2]>0).map(([c,,s])=><i key={c} className={c} style={{flexGrow:s}}/>)}</div>
     <ul className="pm-legend">{partes.filter(p=>p[2]>=60||p[0]==='produtivo').map(([c,l,s])=><li key={c}><i className={c} aria-hidden="true"/>{l} <b>{dur(s)}</b></li>)}</ul>
     {operando(dividir(r.total,medidas.dia))}
    </div>
    {erro&&<p className="o-alert" role="alert">{erro}</p>}
    <ul className="pm-items">{[...visiveis].sort((a,b)=>Number(a.classe!==null)-Number(b.classe!==null)||b.segundos-a.segundos).map(linha)}</ul>
    <div className="rg-drawer-actions"><button ref={fechar} type="button" className="rg-btn lg" onClick={()=>setAberto(false)}>Fechar</button></div>
   </>}
  </aside>
 </div>;
}
