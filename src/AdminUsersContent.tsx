import {useCallback,useEffect,useState} from 'react';
import type {FormEvent} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {useConfirm} from './DashboardLayout';
import {filtrarPerfis,type AdminProfile,type Role} from './adminUsersFilter';

type Departamento={id:string;name:string};
type Empresa={id:string;nome:string};

const ROLE_LABELS:Record<Role,string>={employee:'Funcionário(a)',manager:'Gestor(a)',admin:'Administrador(a)'};

export function AdminUsersContent({db,userId}:{db:SupabaseClient;userId:string}){
 const [perfis,setPerfis]=useState<AdminProfile[]>([]);
 const [departamentos,setDepartamentos]=useState<Departamento[]>([]);
 const [empresas,setEmpresas]=useState<Empresa[]>([]);
 const [loading,setLoading]=useState(true);
 const [erro,setErro]=useState('');
 const [mensagem,setMensagem]=useState('');
 const [busca,setBusca]=useState('');
 const [filtroPapel,setFiltroPapel]=useState('');
 const [filtroDepartamento,setFiltroDepartamento]=useState('');
 const [busyId,setBusyId]=useState('');
 const [editingId,setEditingId]=useState('');
 const {confirm,dialog}=useConfirm();

 const load=useCallback(async()=>{
  setLoading(true);
  const [p,d,e]=await Promise.all([
   db.rpc('admin_list_profiles'),
   db.from('departments').select('id,name').order('name'),
   db.from('empresas').select('id,nome').eq('ativo',true).order('nome'),
  ]);
  if(p.error){setErro(p.error.message)}else{setPerfis((p.data||[]) as AdminProfile[])}
  setDepartamentos((d.data||[]) as Departamento[]);
  setEmpresas((e.data||[]) as Empresa[]);
  setLoading(false);
 },[db]);

 useEffect(()=>{void load()},[load]);

 const visiveis=filtrarPerfis(perfis,busca,filtroPapel,filtroDepartamento);

 return <>
  <ConvidarForm db={db} departamentos={departamentos} empresas={empresas} onDone={()=>{setMensagem('Convite enviado.');void load()}} onError={setErro}/>

  {erro&&<p className="grid-notice" style={{borderRadius:6}}>{erro}</p>}
  {mensagem&&<p className="d-note">{mensagem}</p>}

  <section className="d-card d-pad">
   <div className="d-panelhead">
    <h2>Usuários</h2>
    <small>{loading?'CARREGANDO':`${visiveis.length} DE ${perfis.length}`}</small>
   </div>

   <div className="d-refform" style={{marginBottom:12}}>
    <input className="d-input" type="text" placeholder="Buscar por nome" value={busca} onChange={ev=>setBusca(ev.target.value)}/>
    <select className="d-input" value={filtroPapel} onChange={ev=>setFiltroPapel(ev.target.value)}>
     <option value="">Todos os papéis</option>
     {(['employee','manager','admin'] as Role[]).map(r=><option key={r} value={r}>{ROLE_LABELS[r]}</option>)}
    </select>
    <select className="d-input" value={filtroDepartamento} onChange={ev=>setFiltroDepartamento(ev.target.value)}>
     <option value="">Todos os departamentos</option>
     {departamentos.map(d=><option key={d.id} value={d.id}>{d.name}</option>)}
    </select>
   </div>

   {loading
    ?<p style={{color:'var(--muted)',fontSize:11,padding:'14px 0'}}>Carregando…</p>
    :visiveis.length===0
    ?<p style={{color:'var(--muted)',fontSize:11,padding:'14px 0'}}>Nenhum usuário encontrado.</p>
    :visiveis.map(p=>editingId===p.id
     ?<EditarLinha key={p.id} perfil={p} db={db} departamentos={departamentos} empresas={empresas}
       onCancel={()=>setEditingId('')}
       onSaved={()=>{setEditingId('');setMensagem('Perfil atualizado.');void load()}}
       onError={setErro}/>
     :<Linha key={p.id} perfil={p} souEu={p.id===userId} db={db} busy={busyId===p.id}
       onEditar={()=>setEditingId(p.id)}
       onAtivarDesativar={async()=>{
        if(p.active){
         const ok=await confirm({title:'Desativar usuário',message:`Desativar ${p.full_name}? A pessoa perde acesso imediatamente.`,confirmLabel:'Desativar',danger:true});
         if(!ok)return;
        }
        setBusyId(p.id);setErro('');
        const {error}=await db.rpc('admin_update_profile',{p_user_id:p.id,p_full_name:p.full_name,p_role:p.role,p_department_id:p.department_id,p_active:!p.active,p_empresa_id:p.empresa_id});
        setBusyId('');
        if(error){setErro(error.message);return}
        setMensagem(p.active?'Usuário desativado.':'Usuário ativado.');
        await load();
       }}
       onResetSenha={async()=>{
        setBusyId(p.id);setErro('');
        const base=window.location.origin;
        const {error}=await db.auth.resetPasswordForEmail(p.email,{redirectTo:new URL('/nova-senha',base).href});
        setBusyId('');
        if(error){setErro(error.message);return}
        setMensagem(`E-mail de redefinição enviado para ${p.email}.`);
       }}/>
    )
   }
   {dialog}
  </section>
 </>;
}

function ConvidarForm({db,departamentos,empresas,onDone,onError}:{
 db:SupabaseClient;departamentos:Departamento[];empresas:Empresa[];onDone:()=>void;onError:(msg:string)=>void;
}){
 const [email,setEmail]=useState('');
 const [nome,setNome]=useState('');
 const [papel,setPapel]=useState<Role>('employee');
 const [departamentoId,setDepartamentoId]=useState('');
 const [empresaId,setEmpresaId]=useState('');
 const [enviando,setEnviando]=useState(false);

 async function enviar(ev:FormEvent){
  ev.preventDefault();
  const emailLimpo=email.trim();
  const nomeLimpo=nome.trim();
  if(!emailLimpo||!emailLimpo.includes('@')){onError('Informe um e-mail válido.');return}
  if(!nomeLimpo){onError('Informe o nome da pessoa.');return}
  onError('');
  setEnviando(true);
  const base=window.location.origin;
  const redirectTo=new URL('/nova-senha',base).href;
  const {data,error,response}=await db.functions.invoke<{ok:boolean;error?:string}>('invite-user',{
   body:{email:emailLimpo,full_name:nomeLimpo,role:papel,department_id:departamentoId||null,empresa_id:empresaId||null,redirect_to:redirectTo},
  });
  setEnviando(false);
  if(error){
   let serverMessage:string|undefined;
   try{const body=await response?.json();serverMessage=body?.error}catch{/* response not JSON or already consumed */}
   onError(serverMessage||error.message||'Não foi possível convidar.');
   return;
  }
  if(!data?.ok){onError(data?.error||'Não foi possível convidar.');return}
  setEmail('');setNome('');setPapel('employee');setDepartamentoId('');setEmpresaId('');
  onDone();
 }

 return <section className="d-card d-pad" style={{marginBottom:16}}>
  <div className="d-panelhead"><h2>Convidar usuário</h2></div>
  <form onSubmit={enviar} className="d-refform">
   <input className="d-input" type="email" placeholder="E-mail" value={email} onChange={ev=>setEmail(ev.target.value)}/>
   <input className="d-input" type="text" placeholder="Nome completo" value={nome} onChange={ev=>setNome(ev.target.value)}/>
   <select className="d-input" value={papel} onChange={ev=>setPapel(ev.target.value as Role)}>
    {(['employee','manager','admin'] as Role[]).map(r=><option key={r} value={r}>{ROLE_LABELS[r]}</option>)}
   </select>
   <select className="d-input" value={departamentoId} onChange={ev=>setDepartamentoId(ev.target.value)}>
    <option value="">Sem departamento</option>
    {departamentos.map(d=><option key={d.id} value={d.id}>{d.name}</option>)}
   </select>
   <select className="d-input" value={empresaId} onChange={ev=>setEmpresaId(ev.target.value)}>
    <option value="">Sem empresa</option>
    {empresas.map(e=><option key={e.id} value={e.id}>{e.nome}</option>)}
   </select>
   <button className="d-btn" type="submit" disabled={enviando}>{enviando?'Enviando…':'Convidar'}</button>
  </form>
 </section>;
}

function Linha({perfil,souEu,busy,onEditar,onAtivarDesativar,onResetSenha}:{
 perfil:AdminProfile;souEu:boolean;db:SupabaseClient;busy:boolean;
 onEditar:()=>void;onAtivarDesativar:()=>Promise<void>;onResetSenha:()=>Promise<void>;
}){
 return <div className="d-line">
  <div>
   <b>{perfil.full_name}</b>
   <small>{perfil.email} · {ROLE_LABELS[perfil.role]} · {perfil.department_name||'Sem departamento'} · {perfil.empresa_name||'Sem empresa'}</small>
   {!perfil.active&&<small>Desativado</small>}
  </div>
  <div style={{display:'flex',gap:8}}>
   <button className="d-btn ghost" disabled={souEu||busy} title={souEu?'Peça a outro admin para editar sua própria conta':''} onClick={onEditar}>Editar</button>
   <button className="d-btn ghost" disabled={souEu||busy} title={souEu?'Peça a outro admin para desativar sua própria conta':''} onClick={()=>void onAtivarDesativar()}>
    {busy?'…':perfil.active?'Desativar':'Ativar'}
   </button>
   <button className="d-btn ghost" disabled={busy} onClick={()=>void onResetSenha()}>Redefinir senha</button>
  </div>
 </div>;
}

function EditarLinha({perfil,db,departamentos,empresas,onCancel,onSaved,onError}:{
 perfil:AdminProfile;db:SupabaseClient;departamentos:Departamento[];empresas:Empresa[];
 onCancel:()=>void;onSaved:()=>void;onError:(msg:string)=>void;
}){
 const [nome,setNome]=useState(perfil.full_name);
 const [papel,setPapel]=useState<Role>(perfil.role);
 const [departamentoId,setDepartamentoId]=useState(perfil.department_id||'');
 const [empresaId,setEmpresaId]=useState(perfil.empresa_id||'');
 const [salvando,setSalvando]=useState(false);

 async function salvar(){
  const nomeLimpo=nome.trim();
  if(!nomeLimpo){onError('Informe o nome.');return}
  onError('');
  setSalvando(true);
  const {error}=await db.rpc('admin_update_profile',{
   p_user_id:perfil.id,p_full_name:nomeLimpo,p_role:papel,p_department_id:departamentoId||null,p_active:perfil.active,p_empresa_id:empresaId||null,
  });
  setSalvando(false);
  if(error){onError(error.message);return}
  onSaved();
 }

 return <div className="d-line">
  <div className="d-refform">
   <input className="d-input" type="text" value={nome} onChange={ev=>setNome(ev.target.value)}/>
   <select className="d-input" value={papel} onChange={ev=>setPapel(ev.target.value as Role)}>
    {(['employee','manager','admin'] as Role[]).map(r=><option key={r} value={r}>{ROLE_LABELS[r]}</option>)}
   </select>
   <select className="d-input" value={departamentoId} onChange={ev=>setDepartamentoId(ev.target.value)}>
    <option value="">Sem departamento</option>
    {departamentos.map(d=><option key={d.id} value={d.id}>{d.name}</option>)}
   </select>
   <select className="d-input" value={empresaId} onChange={ev=>setEmpresaId(ev.target.value)}>
    <option value="">Sem empresa</option>
    {empresas.map(e=><option key={e.id} value={e.id}>{e.nome}</option>)}
   </select>
  </div>
  <div style={{display:'flex',gap:8}}>
   <button className="d-btn" disabled={salvando} onClick={()=>void salvar()}>{salvando?'Salvando…':'Salvar'}</button>
   <button className="d-btn ghost" disabled={salvando} onClick={onCancel}>Cancelar</button>
  </div>
 </div>;
}
