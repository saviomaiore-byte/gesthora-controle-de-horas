import {useCallback,useEffect,useState} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {notifyTimerChanged,onTimerChanged} from './timerBus';

/* Cronômetro do Início (pedido de 23/11/2026): o "+ Registrar" troca o relógio
   do dia por este cronômetro, na mesma tela. A gravação é a mesma do cartão de
   cronômetro de Registros — iniciar insere o apontamento em andamento; parar
   abre a classificação e grava pelas mesmas RPCs (finalizar_cronometro_generico
   e, para cronômetro de projeto, stop_project_timer + classificar_cronometro_parado). */

type Rodando={id:string;descricao:string|null;hora_inicio:string;projeto_id:string|null;projetos:{nome:string}|null};
type Ref={id:string;nome:string};
type Projeto=Ref&{status:string|null};
type Destino='projeto'|'nenhum'|'cliente'|'empresa';

const PROVISORIO='Cronômetro em andamento';
const R=140,C=2*Math.PI*R;
const iso=(d:Date)=>[d.getFullYear(),String(d.getMonth()+1).padStart(2,'0'),String(d.getDate()).padStart(2,'0')].join('-');
const relogio=(s:number)=>[Math.floor(s/3600),Math.floor(s/60)%60,Math.floor(s)%60].map(n=>String(n).padStart(2,'0')).join(':');
const hhmm=(v:string)=>new Date(v).toLocaleTimeString('pt-BR',{hour:'2-digit',minute:'2-digit'});

/* Mesma tradução de Registros para a recusa de sobreposição com a coleta. */
function explicarErro(m:string){
 if(m.includes('já confirmado pela captura')||m.includes('já confirmado por sugestão'))
  return 'Esse horário se sobrepõe a tempo que a coleta automática já registrou, e o mesmo tempo entraria em dobro.';
 if(m.includes('intervalos da sessão são imutáveis'))
  return 'Não foi possível ajustar a sessão deste cronômetro. Recarregue a página e tente de novo.';
 return m;
}

export function HomeTimer({db,userId,onRunningChange}:{db:SupabaseClient;userId:string;onRunningChange?:(rodando:boolean)=>void}){
 const [rodando,setRodando]=useState<Rodando|null>(null);
 const [carregado,setCarregado]=useState(false);
 const [agora,setAgora]=useState(Date.now());
 const [tarefa,setTarefa]=useState('');
 const [ocupado,setOcupado]=useState(false);
 const [erro,setErro]=useState('');

 const [aberto,setAberto]=useState(false);
 const [modoProjeto,setModoProjeto]=useState(false);
 const [entryId,setEntryId]=useState('');
 const [titulo,setTitulo]=useState(''),[detalhe,setDetalhe]=useState('');
 const [destino,setDestino]=useState<Destino>('projeto');
 const [projetoId,setProjetoId]=useState(''),[clienteId,setClienteId]=useState(''),[empresaId,setEmpresaId]=useState('');
 const [salvando,setSalvando]=useState(false),[erroModal,setErroModal]=useState('');
 const [projetos,setProjetos]=useState<Projeto[]>([]),[clientes,setClientes]=useState<Ref[]>([]),[empresas,setEmpresas]=useState<Ref[]>([]);

 const carregar=useCallback(async()=>{
  const {data}=await db.from('apontamentos').select('id,descricao,hora_inicio,projeto_id,projetos(nome)')
   .eq('profile_id',userId).eq('status','em_andamento').maybeSingle();
  const r=(data||null) as unknown as Rodando|null;
  setRodando(r);setCarregado(true);onRunningChange?.(!!r);
 },[db,userId,onRunningChange]);

 useEffect(()=>{void carregar()},[carregar]);
 useEffect(()=>onTimerChanged(()=>void carregar()),[carregar]);
 useEffect(()=>{if(!rodando)return;const t=setInterval(()=>setAgora(Date.now()),1000);return()=>clearInterval(t)},[rodando]);
 /* O indicador flutuante do layout repetiria este cronômetro; some enquanto ele está na tela. */
 useEffect(()=>{document.documentElement.dataset.hcHomeTimer='1';return()=>{delete document.documentElement.dataset.hcHomeTimer}},[]);

 async function iniciar(){
  setOcupado(true);setErro('');
  const texto=tarefa.trim();
  /* Sem projeto nem cliente, tipo 'interno' exige descrição (chk_projeto_ou_cliente):
     o que a pessoa digitou serve; vazio, fica o texto provisório de Registros. */
  const {error}=await db.from('apontamentos').insert({profile_id:userId,data:iso(new Date()),modo:'ponto',status:'em_andamento',
   approval_status:'rascunho',tipo:'interno',descricao:texto||PROVISORIO,hora_inicio:new Date().toISOString()});
  setOcupado(false);
  if(error){setErro(explicarErro(error.message));return}
  setAgora(Date.now());
  notifyTimerChanged();
  await carregar();
 }

 async function abrirParar(){
  if(!rodando)return;
  setErro('');
  if(rodando.projeto_id){
   setOcupado(true);
   const {error}=await db.rpc('stop_project_timer',{p_entry_id:rodando.id});
   setOcupado(false);
   if(error){setErro(explicarErro(error.message));return}
   notifyTimerChanged();
  }
  const [p,c,e]=await Promise.all([
   db.from('projetos').select('id,nome,status').order('nome'),
   db.from('clientes').select('id,nome').order('nome'),
   db.from('empresas').select('id,nome').eq('ativo',true).order('nome'),
  ]);
  setProjetos((p.data||[]) as Projeto[]);setClientes((c.data||[]) as Ref[]);setEmpresas((e.data||[]) as Ref[]);
  const descr=rodando.descricao?.trim()||'';
  setModoProjeto(!!rodando.projeto_id);setEntryId(rodando.id);
  setTitulo(tarefa.trim()||(descr&&descr!==PROVISORIO?descr:''));setDetalhe('');setErroModal('');
  setDestino('projeto');setProjetoId(rodando.projeto_id||'');setClienteId('');setEmpresaId('');
  setAberto(true);
 }

 async function salvar(){
  if(salvando)return;
  const p=destino==='projeto'?(projetoId||null):null,c=destino==='cliente'?(clienteId||null):null,e=destino==='empresa'?(empresaId||null):null;
  if(modoProjeto){
   if(!projetoId){setErroModal('Escolha um projeto.');return}
   setSalvando(true);setErroModal('');
   const {error}=await db.rpc('classificar_cronometro_parado',{p_entry_id:entryId,p_titulo:titulo.trim()||null,p_detalhe:detalhe.trim()||null,p_projeto_id:projetoId});
   setSalvando(false);
   if(error){setErroModal(explicarErro(error.message));return}
  }else{
   if(!p&&!c&&!e&&!titulo.trim()){setErroModal('Sem projeto, cliente ou empresa, descreva a atividade.');return}
   setSalvando(true);setErroModal('');
   const {error}=await db.rpc('finalizar_cronometro_generico',{p_entry_id:entryId,p_titulo:titulo.trim()||null,p_detalhe:detalhe.trim()||null,
    p_projeto_id:p,p_cliente_id:c,p_empresa_id:e});
   setSalvando(false);
   if(error){setErroModal(explicarErro(error.message));return}
  }
  notifyTimerChanged();
  setAberto(false);setTarefa('');
  await carregar();
 }

 const decorrido=rodando?Math.max(0,(agora-new Date(rodando.hora_inicio).getTime())/1000):0;
 /* Uma volta por hora: o arco mostra os minutos da hora corrente. */
 const fracao=(decorrido%3600)/3600;
 const t=(fracao*360-90)*Math.PI/180,nx=180+R*Math.cos(t),ny=180+R*Math.sin(t);
 const nomeAtual=rodando?(rodando.descricao&&rodando.descricao!==PROVISORIO?rodando.descricao:'Atividade sem descrição'):'';
 const marcas:[string,number,number,'middle'|'end'|'start'][]=[['00',180,12,'middle'],['15',352,184,'end'],['30',180,356,'middle'],['45',8,184,'start']];

 return <div className="o-timer">
  <div className="o-dial">
   <svg viewBox="0 0 360 360" role="img" aria-label={rodando?`Cronômetro em andamento: ${relogio(decorrido)}`:'Cronômetro parado'}>
    <circle cx="180" cy="180" r={R} className="o-dial-track"/>
    <circle cx="180" cy="180" r="112" className="o-dial-inner"/>
    <circle cx="180" cy="180" r="166" className="o-dial-outer"/>
    {rodando&&fracao>0&&<circle cx="180" cy="180" r={R} className="o-dial-arc" strokeDasharray={`${Math.max(1,fracao*C)} ${C}`} transform="rotate(-90 180 180)"/>}
    {rodando&&<><circle cx={nx} cy={ny} r="6" className="o-dial-now"/><circle cx={nx} cy={ny} r="12" className="o-dial-nowring"/></>}
    {marcas.map(([l,x,y,a])=><text key={l} x={x} y={y} textAnchor={a} className="o-dial-label">{l}</text>)}
   </svg>
   <div className="o-dial-center">
    <span className="o-dial-kicker">{rodando?'CRONOMETRANDO':'NOVA ATIVIDADE'}</span>
    <strong className="o-timer-clock">{relogio(decorrido)}</strong>
    {rodando&&<span className="o-dial-sub"><span className="o-timer-name" title={nomeAtual}>{nomeAtual}</span><span>desde {hhmm(rodando.hora_inicio)}{rodando.projetos?.nome?` · ${rodando.projetos.nome}`:''}</span></span>}
   </div>
  </div>

  {!carregado?<p className="o-timer-hint">Verificando cronômetro…</p>
   :rodando
   ?<div className="o-timer-actions">
     <button type="button" className="o-timer-stop" disabled={ocupado} onClick={()=>void abrirParar()}>
      <svg viewBox="0 0 24 24" aria-hidden="true"><rect x="6" y="6" width="12" height="12" rx="2"/></svg>{ocupado?'Parando…':'Parar e registrar'}
     </button>
    </div>
   :<form className="o-timer-actions" onSubmit={ev=>{ev.preventDefault();void iniciar()}}>
     <label className="o-timer-input">
      <span className="d-sronly">No que você está trabalhando?</span>
      <input value={tarefa} maxLength={200} onChange={ev=>setTarefa(ev.target.value)} placeholder="No que você está trabalhando?"/>
     </label>
     <button type="submit" className="o-timer-play" disabled={ocupado} aria-label="Iniciar cronômetro" title="Iniciar">
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M8 5v14l11-7z"/></svg>
     </button>
    </form>}
  {erro&&<p className="o-alert" role="alert">{erro}</p>}

  {aberto&&<div className="d-confirm-backdrop" role="presentation" onMouseDown={()=>{if(!salvando)setAberto(false)}}>
   <section className="d-confirm-dialog d-timer-start" role="dialog" aria-modal="true" aria-label="Classificar cronômetro" onMouseDown={ev=>ev.stopPropagation()}>
    <h3>No que você trabalhou?</h3>
    <label><span>Atividade <i>· opcional</i></span>
     <input className="d-input" type="text" maxLength={200} autoFocus value={titulo} placeholder="Ex.: revisão da tela de projetos" onChange={ev=>setTitulo(ev.target.value)}/>
    </label>
    <label><span>Descrição <i>· opcional</i></span>
     <input className="d-input" type="text" maxLength={2000} value={detalhe} placeholder="Detalhes que ajudem a lembrar depois" onChange={ev=>setDetalhe(ev.target.value)}/>
    </label>
    {modoProjeto
     ?<label><span>Projeto</span>
       <select className="d-input" value={projetoId} onChange={ev=>setProjetoId(ev.target.value)}>
        {projetos.filter(p=>p.status==='em_andamento'||p.id===projetoId).map(p=><option key={p.id} value={p.id}>{p.nome}</option>)}
       </select>
      </label>
     :<>
      <div className="destino-radios">
       <label className="destino-option"><input type="radio" name="inicio-parar-nivel1" checked={destino==='projeto'} onChange={()=>setDestino('projeto')}/>Projeto</label>
       <label className="destino-option"><input type="radio" name="inicio-parar-nivel1" checked={destino!=='projeto'} onChange={()=>setDestino('nenhum')}/>Outro destino</label>
      </div>
      {destino==='projeto'
       ?<label><span>Projeto</span>
         <select className="d-input" value={projetoId} onChange={ev=>setProjetoId(ev.target.value)}>
          <option value="">Selecione um projeto</option>
          {projetos.map(p=><option key={p.id} value={p.id}>{p.nome}</option>)}
         </select>
        </label>
       :<>
        <div className="destino-radios destino-sub">
         <label className="destino-option"><input type="radio" name="inicio-parar-nivel2" checked={destino==='nenhum'} onChange={()=>setDestino('nenhum')}/>Interno</label>
         <label className="destino-option"><input type="radio" name="inicio-parar-nivel2" checked={destino==='cliente'} onChange={()=>setDestino('cliente')}/>Cliente</label>
         <label className="destino-option"><input type="radio" name="inicio-parar-nivel2" checked={destino==='empresa'} onChange={()=>setDestino('empresa')}/>Empresa</label>
        </div>
        {destino==='cliente'&&<label><span>Cliente</span>
          <select className="d-input" value={clienteId} onChange={ev=>setClienteId(ev.target.value)}>
           <option value="">Selecione um cliente</option>
           {clientes.map(c=><option key={c.id} value={c.id}>{c.nome}</option>)}
          </select>
         </label>}
        {destino==='empresa'&&<label><span>Empresa</span>
          <select className="d-input" value={empresaId} onChange={ev=>setEmpresaId(ev.target.value)}>
           <option value="">Selecione uma empresa</option>
           {empresas.map(e=><option key={e.id} value={e.id}>{e.nome}</option>)}
          </select>
         </label>}
       </>}
     </>}
    {erroModal&&<p className="grid-notice" style={{borderRadius:6,margin:'8px 0 0'}}>{erroModal}</p>}
    <div className="d-confirm-actions">
     <button type="button" className="d-btn ghost" disabled={salvando} onClick={()=>setAberto(false)}>Fechar</button>
     <button type="button" className="d-btn" disabled={salvando} onClick={()=>void salvar()}>{salvando?'Salvando…':'Salvar'}</button>
    </div>
   </section>
  </div>}
 </div>;
}
