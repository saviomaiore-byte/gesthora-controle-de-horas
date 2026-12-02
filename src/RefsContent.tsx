import {useCallback,useEffect,useMemo,useState} from 'react';
import type {FormEvent} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {useConfirm} from './DashboardLayout';
import './refs.css';

type Ref={id:string;nome:string;ativo?:boolean;created_by:string};
type TipoObrigacao={id:string;nome:string;ativo:boolean};
type Carteira={id:string;nome:string};
type ClienteDetalhe={
 id:string;nome:string;cnpj:string|null;endereco:string|null;telefone:string|null;
 estado_civil:string|null;data_nascimento:string|null;contrato:string|null;
 cpf:string|null;rg:string|null;created_by:string;
};
type Aba='clientes'|'empresas';
type Contrato='todos'|'PJ'|'PF'|'sem';

/* Máscaras só de exibição/digitação: o banco guarda o texto como vier, e os
   cadastros antigos já usam o formato pontuado. */
const digitos=(v:string)=>v.replace(/\D/g,'');
function mascaraCnpj(v:string){
 const d=digitos(v).slice(0,14);
 return d.replace(/^(\d{2})(\d)/,'$1.$2').replace(/^(\d{2})\.(\d{3})(\d)/,'$1.$2.$3')
  .replace(/\.(\d{3})(\d)/,'.$1/$2').replace(/(\d{4})(\d)/,'$1-$2');
}
function mascaraCpf(v:string){
 const d=digitos(v).slice(0,11);
 return d.replace(/(\d{3})(\d)/,'$1.$2').replace(/(\d{3})(\d)/,'$1.$2').replace(/(\d{3})(\d{1,2})$/,'$1-$2');
}
function mascaraTelefone(v:string){
 const d=digitos(v).slice(0,11);
 if(d.length<=10)return d.replace(/^(\d{2})(\d)/,'($1) $2').replace(/(\d{4})(\d)/,'$1-$2');
 return d.replace(/^(\d{2})(\d)/,'($1) $2').replace(/(\d{5})(\d)/,'$1-$2');
}
const iniciais=(nome:string)=>nome.trim().split(/\s+/).filter(Boolean).slice(0,2).map(p=>p[0]).join('').toUpperCase()||'?';
const letraDe=(nome:string)=>{const c=nome.trim().normalize('NFD').replace(/[̀-ͯ]/g,'')[0]?.toUpperCase()||'#';return /[A-Z]/.test(c)?c:'#'};
const semAcento=(v:string)=>v.normalize('NFD').replace(/[̀-ͯ]/g,'').toLowerCase();
/* Cadastro incompleto: sem documento ou sem telefone — o que mais faz falta na hora de faturar ou contatar. */
const incompleto=(c:ClienteDetalhe)=>!c.cnpj&&!c.cpf||!c.telefone;

export function RefsContent({db,userId,isAdmin,podeGerenciarObrigacoes}:{db:SupabaseClient;userId:string;isAdmin:boolean;podeGerenciarObrigacoes:boolean}){
 const [empresas,setEmpresas]=useState<Ref[]>([]);
 const [clientes,setClientes]=useState<ClienteDetalhe[]>([]);
 const [loading,setLoading]=useState(true);
 const [,setTipos]=useState<TipoObrigacao[]>([]);
 const [,setVinculos]=useState<Record<string,string[]>>({}); // cliente_id -> [tipo_obrigacao_id]
 const [,setCarteiras]=useState<Carteira[]>([]);
 const [,setCarteiraClientes]=useState<Record<string,string[]>>({}); // carteira_id -> [cliente_id]

 const [aba,setAba]=useState<Aba>('clientes');
 const [busca,setBusca]=useState('');
 const [contrato,setContrato]=useState<Contrato>('todos');
 const [soMeus,setSoMeus]=useState(false);
 const [soIncompletos,setSoIncompletos]=useState(false);
 /* Painel lateral: cliente aberto, 'novo-cliente' ou 'nova-empresa'. */
 const [painel,setPainel]=useState<ClienteDetalhe|'novo-cliente'|'nova-empresa'|null>(null);
 const [erro,setErro]=useState('');
 const [busyId,setBusyId]=useState('');
 const {confirm,dialog}=useConfirm();

 const load=useCallback(async()=>{
  const [e,c,t,vinc,cart,cartCli]=await Promise.all([
   db.from('empresas').select('id,nome,ativo,created_by').order('nome'),
   db.from('vw_clientes_lista_empresa').select('id,nome,cnpj,endereco,telefone,estado_civil,data_nascimento,contrato,cpf,rg,created_by').order('nome'),
   db.from('tipos_obrigacao').select('id,nome,ativo').order('nome'),
   db.from('cliente_tipos_obrigacao').select('cliente_id,tipo_obrigacao_id'),
   db.from('carteiras').select('id,nome').order('nome'),
   db.from('carteira_clientes').select('carteira_id,cliente_id'),
  ]);
  setEmpresas((e.data||[]) as Ref[]);
  setClientes((c.data||[]) as ClienteDetalhe[]);
  setTipos((t.data||[]) as TipoObrigacao[]);
  const porCliente:Record<string,string[]>={};
  for(const v of (vinc.data||[]) as {cliente_id:string;tipo_obrigacao_id:string}[]){
   (porCliente[v.cliente_id]||=[]).push(v.tipo_obrigacao_id);
  }
  setVinculos(porCliente);
  setCarteiras((cart.data||[]) as Carteira[]);
  const porCarteira:Record<string,string[]>={};
  for(const v of (cartCli.data||[]) as {carteira_id:string;cliente_id:string}[]){
   (porCarteira[v.carteira_id]||=[]).push(v.cliente_id);
  }
  setCarteiraClientes(porCarteira);
  setLoading(false);
 },[db]);

 useEffect(()=>{void load()},[load]);

 /* Esc fecha o painel lateral, como na tela de Registros. */
 useEffect(()=>{
  if(!painel)return;
  const onKey=(ev:KeyboardEvent)=>{if(ev.key==='Escape')setPainel(null)};
  window.addEventListener('keydown',onKey);
  return()=>window.removeEventListener('keydown',onKey);
 },[painel]);

 const podeMexer=(r:{created_by:string})=>r.created_by===userId||isAdmin;

 const contagem=useMemo(()=>({
  pj:clientes.filter(c=>c.contrato==='PJ').length,
  pf:clientes.filter(c=>c.contrato==='PF').length,
  sem:clientes.filter(c=>!c.contrato).length,
  incompletos:clientes.filter(incompleto).length,
  meusClientes:clientes.filter(c=>c.created_by===userId).length,
  meusEmpresas:empresas.filter(e=>e.created_by===userId).length,
 }),[clientes,empresas,userId]);

 const q=semAcento(busca.trim());
 const qDig=digitos(busca);
 const clientesVisiveis=useMemo(()=>clientes.filter(c=>
  (contrato==='todos'||(contrato==='sem'?!c.contrato:c.contrato===contrato))&&
  (!soMeus||c.created_by===userId)&&
  (!soIncompletos||incompleto(c))&&
  (!q||semAcento([c.nome,c.endereco,c.estado_civil].join(' ')).includes(q)
     ||(qDig.length>=3&&[c.cnpj,c.cpf,c.telefone,c.rg].some(v=>digitos(v||'').includes(qDig))))
 ),[clientes,contrato,soMeus,soIncompletos,q,qDig,userId]);
 const empresasVisiveis=useMemo(()=>empresas.filter(e=>
  (!soMeus||e.created_by===userId)&&(!q||semAcento(e.nome).includes(q))
 ),[empresas,soMeus,q,userId]);

 /* Índice alfabético, como os dias na tela de Registros: 234 nomes numa lista
    corrida não se percorrem; por letra, sim. */
 const grupos=useMemo(()=>{
  const m=new Map<string,ClienteDetalhe[]>();
  clientesVisiveis.forEach(c=>{const l=letraDe(c.nome);const g=m.get(l);if(g)g.push(c);else m.set(l,[c])});
  return [...m.entries()].sort(([a],[b])=>a==='#'?1:b==='#'?-1:a.localeCompare(b));
 },[clientesVisiveis]);

 async function excluirEmpresa(e:Ref){
  if(!await confirm({title:'Excluir empresa',message:`Excluir a empresa "${e.nome}"? Uma empresa em uso por algum registro ou projeto não pode ser excluída.`,confirmLabel:'Excluir',danger:true}))return;
  setBusyId(e.id);setErro('');
  const {data,error}=await db.from('empresas').delete().eq('id',e.id).select('id');
  setBusyId('');
  /* FK com `on delete restrict`: em uso, o banco recusa em vez de apagar
     projetos e apontamentos junto. */
  if(error){setErro(`Não foi possível excluir: ${error.message}`);return}
  if(!data||data.length===0){setErro('Não foi possível excluir: você não tem permissão para excluir esta empresa.');return}
  await load();
 }

 async function excluirCliente(c:ClienteDetalhe){
  if(!await confirm({title:'Excluir cliente',message:`Excluir "${c.nome}"? Um cliente em uso por algum registro ou projeto não pode ser excluído.`,confirmLabel:'Excluir',danger:true}))return;
  setBusyId(c.id);setErro('');
  const {data,error}=await db.from('clientes').delete().eq('id',c.id).select('id');
  setBusyId('');
  if(error){setErro(`Não foi possível excluir: ${error.message}`);return}
  if(!data||data.length===0){setErro('Não foi possível excluir: você não tem permissão para excluir este cliente.');return}
  if(painel&&typeof painel!=='string'&&painel.id===c.id)setPainel(null);
  await load();
 }

 const total=aba==='clientes'?clientes.length:empresas.length;
 const visiveis=aba==='clientes'?clientesVisiveis.length:empresasVisiveis.length;
 const limparFiltros=()=>{setBusca('');setContrato('todos');setSoMeus(false);setSoIncompletos(false)};

 return <>
  <section className="rg-kpis">
   <article className="rg-kpi">
    <div className="rg-kpi-label"><i/>Clientes</div>
    <div className="rg-kpi-value">{loading?'—':clientes.length}</div>
    <div className="rg-kpi-foot"><b>{contagem.pj}</b> PJ · <b>{contagem.pf}</b> PF{contagem.sem?<> · {contagem.sem} sem contrato</>:null}</div>
    {!loading&&clientes.length>0&&<div className="cd-split" title={`${contagem.pj} PJ · ${contagem.pf} PF · ${contagem.sem} sem contrato`}>
     <i className="pj" style={{width:`${contagem.pj/clientes.length*100}%`}}/>
     <i className="pf" style={{width:`${contagem.pf/clientes.length*100}%`}}/>
    </div>}
   </article>
   <article className="rg-kpi">
    <div className="rg-kpi-label"><i/>Empresas</div>
    <div className="rg-kpi-value">{loading?'—':empresas.length}</div>
    <div className="rg-kpi-foot">{empresas.filter(e=>e.ativo!==false).length} ativas</div>
   </article>
   <article className="rg-kpi warn">
    <div className="rg-kpi-label"><i/>Cadastros incompletos</div>
    <div className="rg-kpi-value">{loading?'—':contagem.incompletos}</div>
    <button type="button" className="rg-link" disabled={!contagem.incompletos}
     onClick={()=>{setAba('clientes');setSoIncompletos(true)}}>Sem documento ou telefone →</button>
   </article>
   <article className="rg-kpi">
    <div className="rg-kpi-label"><i/>Criados por você</div>
    <div className="rg-kpi-value">{loading?'—':contagem.meusClientes+contagem.meusEmpresas}</div>
    <div className="rg-kpi-foot">{contagem.meusClientes} clientes · {contagem.meusEmpresas} empresas{isAdmin?' · admin edita todos':''}</div>
   </article>
  </section>

  <section className="rg-panel">
   <div className="rg-panelhead cd-head">
    <div className="cd-tabs" role="tablist" aria-label="Tipo de cadastro">
     <button type="button" role="tab" aria-selected={aba==='clientes'} className={aba==='clientes'?'on':''} onClick={()=>setAba('clientes')}>
      Clientes <span>{clientes.length}</span></button>
     <button type="button" role="tab" aria-selected={aba==='empresas'} className={aba==='empresas'?'on':''} onClick={()=>setAba('empresas')}>
      Empresas <span>{empresas.length}</span></button>
    </div>
    <button type="button" className="rg-btn primary" onClick={()=>{setErro('');setPainel(aba==='clientes'?'novo-cliente':'nova-empresa')}}>
     <svg viewBox="0 0 24 24"><path d="M12 5v14M5 12h14"/></svg>{aba==='clientes'?'Novo cliente':'Nova empresa'}
    </button>
   </div>

   <div className="rg-toolbar">
    <div className="rg-field rg-search">
     <svg viewBox="0 0 24 24"><circle cx="11" cy="11" r="7"/><path d="m20 20-3.5-3.5"/></svg>
     <input value={busca} onChange={ev=>setBusca(ev.target.value)} aria-label="Buscar"
      placeholder={aba==='clientes'?'Buscar por nome, CNPJ, CPF, telefone ou endereço…':'Buscar empresa…'}/>
    </div>
    {aba==='clientes'&&<div className="rg-seg" role="group" aria-label="Contrato">
     {([['todos','Todos'],['PJ','PJ'],['PF','PF'],['sem','Sem contrato']] as [Contrato,string][]).map(([v,l])=>
      <button key={v} type="button" className={contrato===v?'on':''} onClick={()=>setContrato(v)}>{l}</button>)}
    </div>}
   </div>

   <div className="rg-chips">
    <span className="rg-muted">Mostrar</span>
    <button type="button" className={`rg-chip${!soMeus&&!soIncompletos?' on':''}`} onClick={()=>{setSoMeus(false);setSoIncompletos(false)}}>Todos <span>{total}</span></button>
    <button type="button" className={`rg-chip${soMeus?' on':''}`} onClick={()=>setSoMeus(v=>!v)}>Criados por mim <span>{aba==='clientes'?contagem.meusClientes:contagem.meusEmpresas}</span></button>
    {aba==='clientes'&&<button type="button" className={`rg-chip${soIncompletos?' on':''}`} onClick={()=>setSoIncompletos(v=>!v)}>Incompletos <span>{contagem.incompletos}</span></button>}
    <span className="rg-spacer"/>
    {visiveis!==total&&<button type="button" className="rg-link cd-clear" onClick={limparFiltros}>Limpar filtros</button>}
   </div>

   {erro&&<p className="grid-notice" style={{borderRadius:6,margin:'12px 16px'}}>{erro}</p>}

   {loading
    ?<div className="rg-empty">Carregando cadastros…</div>
    :aba==='clientes'
    ?(clientesVisiveis.length===0
      ?<div className="rg-empty">{clientes.length?'Nenhum cliente encontrado para esses filtros.':'Nenhum cliente cadastrado ainda.'}</div>
      :<div className="rg-tablewrap"><table className="rg-table cd-table">
        <thead><tr>
         <th>Cliente</th><th>Documento</th><th>Telefone</th><th>Contrato</th><th>Cadastro</th><th className="r rg-opscol"/>
        </tr></thead>
        <tbody>
         {grupos.map(([letra,lista])=>[
          <tr key={`l-${letra}`} className="rg-day"><td colSpan={6}><div>
           <span className="rg-day-name cd-letter">{letra}</span>
           <span className="rg-day-total">{lista.length} {lista.length===1?'cliente':'clientes'}</span>
          </div></td></tr>,
          ...lista.map(c=>{
           const doc=c.cnpj||(podeGerenciarObrigacoes?c.cpf:null);
           const docTipo=c.cnpj?'CNPJ':c.cpf&&podeGerenciarObrigacoes?'CPF':'';
           return <tr key={c.id} className="rg-item cd-row" onClick={()=>{setErro('');setPainel(c)}}>
            <td className="c-act"><div className="rg-act">
             <span className="rg-appic cd-avatar">{iniciais(c.nome)}</span>
             <div className="rg-act-text">
              <div className="rg-act-t" title={c.nome}>{c.nome}</div>
              <div className="rg-act-s" title={c.endereco||''}>{c.endereco||'Sem endereço'}</div>
             </div>
            </div></td>
            <td>{doc?<span className="cd-doc"><small>{docTipo}</small>{doc}</span>:<span className="rg-none">—</span>}</td>
            <td>{c.telefone?<span className="cd-mono">{c.telefone}</span>:<span className="rg-none">—</span>}</td>
            <td>{c.contrato?<span className={`rg-status ${c.contrato==='PJ'?'ok':'sent'}`}>{c.contrato}</span>:<span className="rg-none">—</span>}</td>
            <td>{incompleto(c)?<span className="rg-status draft">Incompleto</span>:<span className="rg-status ok">Completo</span>}</td>
            <td className="c-ops r" onClick={ev=>ev.stopPropagation()}><div className="rg-ops">
             <button type="button" className="rg-icon" onClick={()=>{setErro('');setPainel(c)}} title={podeMexer(c)?'Editar':'Ver detalhes'}>
              {podeMexer(c)
               ?<svg viewBox="0 0 24 24"><path d="M4 20h4L19 9l-4-4L4 16v4z"/></svg>
               :<svg viewBox="0 0 24 24"><path d="M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7S2 12 2 12z"/><circle cx="12" cy="12" r="3"/></svg>}
             </button>
             {podeMexer(c)&&<button type="button" className="rg-icon danger" disabled={busyId===c.id} onClick={()=>void excluirCliente(c)} title="Excluir">
              <svg viewBox="0 0 24 24"><path d="M4 7h16M10 11v6M14 11v6M6 7l1 13h10l1-13M9 7V4h6v3"/></svg></button>}
            </div></td>
           </tr>;
          }),
         ])}
        </tbody>
       </table></div>)
    :(empresasVisiveis.length===0
      ?<div className="rg-empty">{empresas.length?'Nenhuma empresa encontrada para esses filtros.':'Nenhuma empresa cadastrada ainda.'}</div>
      :<div className="rg-tablewrap"><table className="rg-table cd-table">
        <thead><tr><th>Empresa</th><th>Situação</th><th>Cadastro</th><th className="r rg-opscol"/></tr></thead>
        <tbody>
         {empresasVisiveis.map(e=><tr key={e.id} className="rg-item">
          <td className="c-act"><div className="rg-act">
           <span className="rg-appic cd-avatar emp">{iniciais(e.nome)}</span>
           <div className="rg-act-text"><div className="rg-act-t" title={e.nome}>{e.nome}</div></div>
          </div></td>
          <td>{e.ativo===false?<span className="rg-status bad">Inativa</span>:<span className="rg-status ok">Ativa</span>}</td>
          <td><span className="rg-tag">{e.created_by===userId?'Criada por você':'Equipe'}</span></td>
          <td className="c-ops r"><div className="rg-ops">
           {podeMexer(e)&&<button type="button" className="rg-icon danger" disabled={busyId===e.id} onClick={()=>void excluirEmpresa(e)} title="Excluir">
            <svg viewBox="0 0 24 24"><path d="M4 7h16M10 11v6M14 11v6M6 7l1 13h10l1-13M9 7V4h6v3"/></svg></button>}
          </div></td>
         </tr>)}
        </tbody>
       </table></div>)}

   <div className="rg-foot">
    <span>Exibindo {visiveis} de {total} {aba==='clientes'?'clientes':'empresas'}</span>
    <span>Só quem criou (ou um admin) edita ou exclui.</span>
   </div>
  </section>

  <p className="d-note">
   Qualquer pessoa ativa vê todos os cadastros. Um item em uso por algum registro ou projeto
   não pode ser excluído — o banco recusa para preservar o histórico.
  </p>

  <div className={`rg-scrim${painel?' show':''}`} onMouseDown={()=>setPainel(null)}/>
  <aside className={`rg-drawer${painel?' show':''}`} aria-hidden={!painel}
   aria-label={painel==='nova-empresa'?'Nova empresa':painel==='novo-cliente'?'Novo cliente':'Cliente'}>
   {painel==='nova-empresa'
    ?<NovaEmpresaForm db={db} onFechar={()=>setPainel(null)} onSalvo={async()=>{setPainel(null);await load()}}/>
    :painel
    ?<ClienteForm key={painel==='novo-cliente'?'novo':painel.id} db={db}
      cliente={painel==='novo-cliente'?null:painel}
      podeEditar={painel==='novo-cliente'||podeMexer(painel)} podeVerSensivel={podeGerenciarObrigacoes}
      onFechar={()=>setPainel(null)} onSalvo={async()=>{setPainel(null);await load()}}
      onExcluir={painel!=='novo-cliente'&&podeMexer(painel)?()=>void excluirCliente(painel):undefined}/>
    :null}
  </aside>
  {dialog}
 </>;
}

function NovaEmpresaForm({db,onFechar,onSalvo}:{db:SupabaseClient;onFechar:()=>void;onSalvo:()=>Promise<void>}){
 const [nome,setNome]=useState('');
 const [erro,setErro]=useState('');
 const [salvando,setSalvando]=useState(false);

 async function salvar(ev:FormEvent){
  ev.preventDefault();
  const limpo=nome.trim();
  if(!limpo){setErro('Informe o nome da empresa.');return}
  setErro('');setSalvando(true);
  const {error}=await db.from('empresas').insert({nome:limpo});
  setSalvando(false);
  if(error){setErro(error.message);return}
  await onSalvo();
 }

 return <>
  <div className="rg-drawer-head">
   <div className="d-eyebrow">CADASTRO</div>
   <h3>Nova empresa</h3>
  </div>
  <form className="rg-form" onSubmit={salvar}>
   <div className="rg-form-fields">
    <label className="rg-fl"><span>Nome da empresa</span>
     <input className="rg-in" type="text" maxLength={120} autoFocus value={nome} onChange={ev=>setNome(ev.target.value)} placeholder="Ex.: Empresa Exemplo"/>
    </label>
    {erro&&<p className="grid-notice" style={{borderRadius:6,margin:0}}>{erro}</p>}
   </div>
   <div className="rg-drawer-actions">
    <button className="rg-btn lg" type="button" onClick={onFechar}>Cancelar</button>
    <button className="rg-btn lg primary" type="submit" disabled={salvando}>{salvando?'Salvando…':'Salvar'}</button>
   </div>
  </form>
 </>;
}

/* Mesmo formulário para criar e editar. Só quem criou o cliente (ou um admin)
   pode editar — o banco recusa silenciosamente (0 linhas, sem erro) quando a
   RLS bloqueia, então a tela mostra os campos só para leitura nesse caso. */
function ClienteForm({db,cliente,podeEditar,podeVerSensivel,onFechar,onSalvo,onExcluir}:{
 db:SupabaseClient;cliente:ClienteDetalhe|null;podeEditar:boolean;podeVerSensivel:boolean;
 onFechar:()=>void;onSalvo:()=>Promise<void>;onExcluir?:()=>void;
}){
 const [nome,setNome]=useState(cliente?.nome||'');
 const [contrato,setContrato]=useState(cliente?.contrato||'');
 const [cnpj,setCnpj]=useState(cliente?.cnpj||'');
 const [cpf,setCpf]=useState(cliente?.cpf||'');
 const [rg,setRg]=useState(cliente?.rg||'');
 const [telefone,setTelefone]=useState(cliente?.telefone||'');
 const [endereco,setEndereco]=useState(cliente?.endereco||'');
 const [estadoCivil,setEstadoCivil]=useState(cliente?.estado_civil||'');
 const [dataNascimento,setDataNascimento]=useState(cliente?.data_nascimento||'');
 const [erro,setErro]=useState('');
 const [salvando,setSalvando]=useState(false);
 const so=!podeEditar;

 async function salvar(ev:FormEvent){
  ev.preventDefault();
  if(so)return;
  if(!nome.trim()){setErro('Informe o nome.');return}
  setSalvando(true);setErro('');
  const payload:Record<string,string|null>={
   nome:nome.trim(),cnpj:cnpj.trim()||null,telefone:telefone.trim()||null,
   endereco:endereco.trim()||null,estado_civil:estadoCivil.trim()||null,
   data_nascimento:dataNascimento||null,contrato:contrato||null,
  };
  // só inclui cpf/rg se este usuário pode vê-los e o valor mudou — do
  // contrário reenviar um campo nunca tocado (papel desatualizado nesta
  // sessão, por exemplo) apagaria um CPF/RG já cadastrado por engano.
  if(podeVerSensivel&&cpf.trim()!==(cliente?.cpf||'')){payload.cpf=cpf.trim()||null}
  if(podeVerSensivel&&rg.trim()!==(cliente?.rg||'')){payload.rg=rg.trim()||null}
  const {data,error}=cliente
   ?await db.from('clientes').update(payload).eq('id',cliente.id).select('id')
   :await db.from('clientes').insert(payload).select('id');
  setSalvando(false);
  if(error){setErro(error.message);return}
  // RLS recusa silenciosamente (0 linhas, sem erro) se a pessoa não tem
  // permissão — sem isso o formulário pareceria ter salvo sem ter salvo nada.
  if(!data||data.length===0){setErro('Não foi possível salvar: você não tem permissão para editar este cliente.');return}
  await onSalvo();
 }

 return <>
  <div className="rg-drawer-head cd-drawer-head">
   <span className="rg-appic cd-avatar lg">{iniciais(nome||'?')}</span>
   <div style={{minWidth:0}}>
    <div className="d-eyebrow">{cliente?'CLIENTE':'NOVO CADASTRO'}</div>
    <h3 title={nome}>{cliente?(nome||'Cliente'):'Novo cliente'}</h3>
   </div>
  </div>
  <form className="rg-form" onSubmit={salvar}>
   <div className="rg-form-fields">
    <div className="cd-section">Identificação</div>
    <label className="rg-fl"><span>Nome / razão social</span>
     <input className="rg-in" type="text" maxLength={120} autoFocus={!cliente} value={nome} disabled={so} onChange={ev=>setNome(ev.target.value)}/>
    </label>
    <div className="rg-form-row">
     <label className="rg-fl"><span>Contrato</span>
      <select className="rg-in" value={contrato} disabled={so} onChange={ev=>setContrato(ev.target.value)}>
       <option value="">—</option>
       <option value="PJ">PJ · pessoa jurídica</option>
       <option value="PF">PF · pessoa física</option>
      </select>
     </label>
     <label className="rg-fl"><span>CNPJ</span>
      <input className="rg-in cd-mono" type="text" inputMode="numeric" maxLength={18} value={cnpj} disabled={so}
       placeholder="00.000.000/0000-00" onChange={ev=>setCnpj(mascaraCnpj(ev.target.value))}/>
     </label>
    </div>
    {podeVerSensivel&&<div className="rg-form-row">
     <label className="rg-fl"><span>CPF</span>
      <input className="rg-in cd-mono" type="text" inputMode="numeric" maxLength={14} value={cpf} disabled={so}
       placeholder="000.000.000-00" onChange={ev=>setCpf(mascaraCpf(ev.target.value))}/>
     </label>
     <label className="rg-fl"><span>RG</span>
      <input className="rg-in cd-mono" type="text" maxLength={20} value={rg} disabled={so} onChange={ev=>setRg(ev.target.value)}/>
     </label>
    </div>}

    <div className="cd-section">Contato</div>
    <label className="rg-fl"><span>Telefone</span>
     <input className="rg-in cd-mono" type="tel" maxLength={15} value={telefone} disabled={so}
      placeholder="(00) 00000-0000" onChange={ev=>setTelefone(mascaraTelefone(ev.target.value))}/>
    </label>
    <label className="rg-fl"><span>Endereço</span>
     <input className="rg-in" type="text" maxLength={120} value={endereco} disabled={so} onChange={ev=>setEndereco(ev.target.value)}/>
    </label>

    <div className="cd-section">Dados pessoais <i>· pessoa física</i></div>
    <div className="rg-form-row">
     <label className="rg-fl"><span>Estado civil</span>
      <input className="rg-in" type="text" maxLength={120} value={estadoCivil} disabled={so} onChange={ev=>setEstadoCivil(ev.target.value)}/>
     </label>
     <label className="rg-fl"><span>Data de nascimento</span>
      <input className="rg-in" type="date" value={dataNascimento} disabled={so} onChange={ev=>setDataNascimento(ev.target.value)}/>
     </label>
    </div>

    {so&&<p className="rg-form-note">Só quem criou este cliente (ou um admin) pode editar ou excluir.</p>}
    {erro&&<p className="grid-notice" style={{borderRadius:6,margin:0}}>{erro}</p>}
   </div>
   <div className="rg-drawer-actions">
    {onExcluir&&<button className="rg-btn lg danger cd-left" type="button" onClick={onExcluir}>Excluir</button>}
    <button className="rg-btn lg" type="button" onClick={onFechar}>{so?'Fechar':'Cancelar'}</button>
    {!so&&<button className="rg-btn lg primary" type="submit" disabled={salvando}>{salvando?'Salvando…':'Salvar'}</button>}
   </div>
  </form>
 </>;
}

function TiposObrigacaoCard({db,tipos,podeEditar,onChange}:{
 db:SupabaseClient;tipos:TipoObrigacao[];podeEditar:boolean;onChange:()=>Promise<void>;
}){
 const [nome,setNome]=useState('');
 const [erro,setErro]=useState('');
 const [salvando,setSalvando]=useState(false);
 const [busyId,setBusyId]=useState('');
 const {confirm,dialog}=useConfirm();

 async function criar(ev:FormEvent){
  ev.preventDefault();
  const limpo=nome.trim();
  if(!limpo){setErro('Informe o nome do tipo de obrigação.');return}
  setErro('');setSalvando(true);
  const {error}=await db.from('tipos_obrigacao').insert({nome:limpo});
  setSalvando(false);
  if(error){setErro(error.message);return}
  setNome('');
  await onChange();
 }

 async function excluir(item:TipoObrigacao){
  if(!await confirm({title:'Excluir tipo de obrigação',message:`Excluir "${item.nome}"?`,confirmLabel:'Excluir',danger:true}))return;
  setBusyId(item.id);setErro('');
  const {error}=await db.from('tipos_obrigacao').delete().eq('id',item.id);
  setBusyId('');
  if(error){setErro(`Não foi possível excluir: ${error.message}`);return}
  await onChange();
 }

 return <section className="d-card d-pad">
  <div className="d-panelhead">
   <h2>Tipos de obrigação</h2>
   <small>{tipos.length} CADASTRADOS</small>
  </div>
  {podeEditar&&<form onSubmit={criar} className="d-refform">
   <input className="d-input" type="text" maxLength={120} value={nome}
    placeholder="Nome do novo tipo de obrigação" onChange={ev=>setNome(ev.target.value)}/>
   <button className="d-btn" type="submit" disabled={salvando}>{salvando?'Salvando…':'Adicionar'}</button>
  </form>}
  {erro&&<p className="grid-notice" style={{borderRadius:6}}>{erro}</p>}
  {tipos.length===0
   ?<p style={{color:'var(--muted)',fontSize:11,padding:'14px 0'}}>Nenhum tipo de obrigação cadastrado ainda.</p>
   :tipos.map(t=><div className="d-line" key={t.id}>
     <b>{t.nome}</b>
     {podeEditar&&<button className="d-btn ghost" disabled={busyId===t.id} onClick={()=>void excluir(t)}>
      {busyId===t.id?'…':'Excluir'}
     </button>}
    </div>)}
  {dialog}
 </section>;
}

function VinculoObrigacoesCard({db,clientes,tipos,vinculos,podeEditar,onChange}:{
 db:SupabaseClient;clientes:Ref[];tipos:TipoObrigacao[];vinculos:Record<string,string[]>;
 podeEditar:boolean;onChange:()=>Promise<void>;
}){
 const [clienteId,setClienteId]=useState('');
 const [erro,setErro]=useState('');
 const [busyTipo,setBusyTipo]=useState('');
 const marcados=vinculos[clienteId]||[];

 async function alternar(tipoId:string,marcado:boolean){
  if(!clienteId)return;
  setBusyTipo(tipoId);setErro('');
  const {error}=marcado
   ?await db.from('cliente_tipos_obrigacao').delete().eq('cliente_id',clienteId).eq('tipo_obrigacao_id',tipoId)
   :await db.from('cliente_tipos_obrigacao').insert({cliente_id:clienteId,tipo_obrigacao_id:tipoId});
  setBusyTipo('');
  if(error){setErro(error.message);return}
  await onChange();
 }

 return <section className="d-card d-pad">
  <div className="d-panelhead"><h2>Obrigações por cliente</h2></div>
  <select className="d-input" value={clienteId} onChange={ev=>setClienteId(ev.target.value)}>
   <option value="">Selecione um cliente</option>
   {clientes.map(c=><option key={c.id} value={c.id}>{c.nome}</option>)}
  </select>
  {erro&&<p className="grid-notice" style={{borderRadius:6}}>{erro}</p>}
  {!clienteId
   ?<p style={{color:'var(--muted)',fontSize:11,padding:'14px 0'}}>Escolha um cliente para ver/editar as obrigações dele.</p>
   :tipos.length===0
   ?<p style={{color:'var(--muted)',fontSize:11,padding:'14px 0'}}>Cadastre ao menos um tipo de obrigação primeiro.</p>
   :tipos.map(t=>{
     const marcado=marcados.includes(t.id);
     return <div className="d-line" key={t.id}>
      <label style={{display:'flex',gap:8,alignItems:'center'}}>
       <input type="checkbox" checked={marcado} disabled={!podeEditar||busyTipo===t.id}
        onChange={()=>void alternar(t.id,marcado)}/>
       {t.nome}
      </label>
     </div>;
    })}
 </section>;
}

function CarteirasCard({db,carteiras,onChange}:{
 db:SupabaseClient;carteiras:Carteira[];onChange:()=>Promise<void>;
}){
 const [nome,setNome]=useState('');
 const [erro,setErro]=useState('');
 const [salvando,setSalvando]=useState(false);
 const [busyId,setBusyId]=useState('');
 const {confirm,dialog}=useConfirm();

 async function criar(ev:FormEvent){
  ev.preventDefault();
  const limpo=nome.trim();
  if(!limpo){setErro('Informe o nome da carteira.');return}
  setErro('');setSalvando(true);
  const {error}=await db.from('carteiras').insert({nome:limpo});
  setSalvando(false);
  if(error){setErro(error.message);return}
  setNome('');
  await onChange();
 }

 async function excluir(item:Carteira){
  if(!await confirm({title:'Excluir carteira',message:`Excluir "${item.nome}"? Os clientes continuam existindo, só o agrupamento é removido.`,confirmLabel:'Excluir',danger:true}))return;
  setBusyId(item.id);setErro('');
  const {error}=await db.from('carteiras').delete().eq('id',item.id);
  setBusyId('');
  if(error){setErro(`Não foi possível excluir: ${error.message}`);return}
  await onChange();
 }

 return <section className="d-card d-pad">
  <div className="d-panelhead">
   <h2>Carteiras</h2>
   <small>{carteiras.length} CADASTRADAS</small>
  </div>
  <form onSubmit={criar} className="d-refform">
   <input className="d-input" type="text" maxLength={120} value={nome}
    placeholder="Nome da nova carteira" onChange={ev=>setNome(ev.target.value)}/>
   <button className="d-btn" type="submit" disabled={salvando}>{salvando?'Salvando…':'Adicionar'}</button>
  </form>
  {erro&&<p className="grid-notice" style={{borderRadius:6}}>{erro}</p>}
  {carteiras.length===0
   ?<p style={{color:'var(--muted)',fontSize:11,padding:'14px 0'}}>Nenhuma carteira cadastrada ainda.</p>
   :carteiras.map(c=><div className="d-line" key={c.id}>
     <b>{c.nome}</b>
     <button className="d-btn ghost" disabled={busyId===c.id} onClick={()=>void excluir(c)}>
      {busyId===c.id?'…':'Excluir'}
     </button>
    </div>)}
  {dialog}
 </section>;
}

function CarteiraClientesCard({db,carteiras,clientes,vinculos,onChange}:{
 db:SupabaseClient;carteiras:Carteira[];clientes:Ref[];vinculos:Record<string,string[]>;
 onChange:()=>Promise<void>;
}){
 const [carteiraId,setCarteiraId]=useState('');
 const [erro,setErro]=useState('');
 const [busyCliente,setBusyCliente]=useState('');
 const marcados=vinculos[carteiraId]||[];

 async function alternar(clienteId:string,marcado:boolean){
  if(!carteiraId)return;
  setBusyCliente(clienteId);setErro('');
  const {error}=marcado
   ?await db.from('carteira_clientes').delete().eq('carteira_id',carteiraId).eq('cliente_id',clienteId)
   :await db.from('carteira_clientes').insert({carteira_id:carteiraId,cliente_id:clienteId});
  setBusyCliente('');
  if(error){setErro(error.message);return}
  await onChange();
 }

 return <section className="d-card d-pad">
  <div className="d-panelhead"><h2>Clientes por carteira</h2></div>
  <select className="d-input" value={carteiraId} onChange={ev=>setCarteiraId(ev.target.value)}>
   <option value="">Selecione uma carteira</option>
   {carteiras.map(c=><option key={c.id} value={c.id}>{c.nome}</option>)}
  </select>
  {erro&&<p className="grid-notice" style={{borderRadius:6}}>{erro}</p>}
  {!carteiraId
   ?<p style={{color:'var(--muted)',fontSize:11,padding:'14px 0'}}>Escolha uma carteira para ver/editar os clientes dela.</p>
   :clientes.length===0
   ?<p style={{color:'var(--muted)',fontSize:11,padding:'14px 0'}}>Cadastre ao menos um cliente primeiro.</p>
   :clientes.map(c=>{
     const marcado=marcados.includes(c.id);
     return <div className="d-line" key={c.id}>
      <label style={{display:'flex',gap:8,alignItems:'center'}}>
       <input type="checkbox" checked={marcado} disabled={busyCliente===c.id}
        onChange={()=>void alternar(c.id,marcado)}/>
       {c.nome}
      </label>
     </div>;
    })}
 </section>;
}
