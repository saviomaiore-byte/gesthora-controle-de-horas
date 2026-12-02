import {useEffect,useState} from 'react';
import type {FormEvent} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {PageHead} from './DashboardLayout';
import {Avatar,esquecerAvatar,useAvatarUrls} from './avatars';
import './team.css';

/* Meu perfil: a própria pessoa troca foto, nome e cargo. Papel, empresa e
   ativo continuam só com o administrador (tela Administração). */
type Perfil={id:string;full_name:string;cargo:string|null;avatar_key:string|null;role:string};
const PAPEL:Record<string,string>={admin:'Administrador',manager:'Gestor',employee:'Colaborador'};
const TIPOS=['image/jpeg','image/png','image/webp'];

export function PerfilContent({db,userId,onAtualizado}:{db:SupabaseClient;userId:string;onAtualizado?:()=>void}){
 const [perfil,setPerfil]=useState<Perfil|null>(null);
 const [nome,setNome]=useState('');
 const [cargo,setCargo]=useState('');
 const [foto,setFoto]=useState<File|null>(null);
 const [preview,setPreview]=useState('');
 const [removerFoto,setRemoverFoto]=useState(false);
 const [erro,setErro]=useState('');
 const [ok,setOk]=useState('');
 const [salvando,setSalvando]=useState(false);

 useEffect(()=>{
  void db.from('profiles').select('id,full_name,cargo,avatar_key,role').eq('id',userId).single().then(({data,error})=>{
   if(error){setErro(error.message);return}
   const p=data as Perfil;setPerfil(p);setNome(p.full_name);setCargo(p.cargo||'');
  });
 },[db,userId]);
 useEffect(()=>()=>{if(preview)URL.revokeObjectURL(preview)},[preview]);
 const urls=useAvatarUrls(db,[perfil?.avatar_key]);
 const urlAtual=removerFoto?undefined:preview||(perfil?.avatar_key?urls[perfil.avatar_key]:undefined);

 function escolher(f:File|undefined){
  if(!f)return;
  if(!TIPOS.includes(f.type)){setErro('Use uma imagem JPG, PNG ou WebP.');return}
  if(f.size>2*1024*1024){setErro('A foto pode ter no máximo 2 MB.');return}
  setErro('');setOk('');setFoto(f);setRemoverFoto(false);setPreview(URL.createObjectURL(f));
 }

 async function salvar(ev:FormEvent){
  ev.preventDefault();
  if(!perfil)return;
  if(!nome.trim()){setErro('Informe seu nome.');return}
  setErro('');setOk('');setSalvando(true);
  let chave=removerFoto?null:perfil.avatar_key;
  if(foto){
   const ext=foto.type==='image/png'?'png':foto.type==='image/webp'?'webp':'jpg';
   chave=`${userId}/${Date.now()}.${ext}`;
   const up=await db.storage.from('avatars').upload(chave,foto,{contentType:foto.type,upsert:false});
   if(up.error){setSalvando(false);setErro(`Não foi possível enviar a foto: ${up.error.message}`);return}
  }
  const {data,error}=await db.rpc('atualizar_meu_perfil',{p_full_name:nome.trim(),p_cargo:cargo.trim()||null,p_avatar_key:chave});
  if(error){setSalvando(false);setErro(error.message);return}
  /* A foto anterior sai do Storage depois que o perfil já aponta para a nova. */
  if(perfil.avatar_key&&perfil.avatar_key!==chave){
   esquecerAvatar(perfil.avatar_key);
   await db.storage.from('avatars').remove([perfil.avatar_key]);
  }
  const novo=data as Perfil;
  setPerfil(novo);setFoto(null);setPreview('');setRemoverFoto(false);setSalvando(false);setOk('Perfil atualizado.');
  window.dispatchEvent(new Event('hc-perfil-atualizado'));
  onAtualizado?.();
 }

 return <>
  <PageHead eyebrow="CONTA" title="Meu perfil." subtitle="Sua foto, nome e cargo aparecem para os gestores da sua empresa no painel da equipe."/>
  {!perfil?<p style={{color:'var(--muted)',fontSize:11}}>{erro||'Carregando…'}</p>
   :<form className="tm-perfil rg-panel" onSubmit={salvar}>
    <div className="tm-perfil-foto">
     <Avatar id={perfil.id} nome={nome||perfil.full_name} url={urlAtual} size={120}/>
     <label className="rg-btn">Trocar foto
      <input type="file" accept="image/jpeg,image/png,image/webp" hidden onChange={ev=>{escolher(ev.target.files?.[0]);ev.target.value=''}}/>
     </label>
     {(perfil.avatar_key||foto)&&!removerFoto&&<button type="button" className="rg-link tm-remover" onClick={()=>{setFoto(null);setPreview('');setRemoverFoto(true)}}>Remover foto</button>}
     <small className="rg-muted">JPG, PNG ou WebP · até 2 MB</small>
    </div>
    <div className="rg-form-fields tm-perfil-campos">
     <label className="rg-fl"><span>Nome completo</span><input className="rg-in" maxLength={120} value={nome} onChange={ev=>setNome(ev.target.value)}/></label>
     <label className="rg-fl"><span>Cargo <i>· ex.: Analista Contábil</i></span><input className="rg-in" maxLength={80} value={cargo} onChange={ev=>setCargo(ev.target.value)}/></label>
     <label className="rg-fl"><span>Papel no sistema <i>· definido pelo administrador</i></span><input className="rg-in" disabled value={PAPEL[perfil.role]||perfil.role}/></label>
     {erro&&<p className="grid-notice" style={{borderRadius:6,margin:0}}>{erro}</p>}
     {ok&&<p className="tm-ok">{ok}</p>}
     <div className="rg-drawer-actions"><button className="rg-btn lg primary" type="submit" disabled={salvando}>{salvando?'Salvando…':'Salvar perfil'}</button></div>
    </div>
   </form>}
 </>;
}
