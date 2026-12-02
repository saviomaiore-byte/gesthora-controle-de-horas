import {createElement,useEffect,useState} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';

/* Fotos de perfil: bucket privado "avatars" (pasta = id da pessoa). A URL é
   assinada e dura 1 h; guardamos em memória para não pedir de novo a cada tela. */
const cache=new Map<string,{url:string;ate:number}>();

export function useAvatarUrls(db:SupabaseClient,keys:(string|null|undefined)[]){
 const validos=[...new Set(keys.filter(Boolean) as string[])].sort();
 const chave=validos.join('|');
 const [urls,setUrls]=useState<Record<string,string>>({});
 useEffect(()=>{
  let vivo=true;
  const agora=Date.now();
  const prontos:Record<string,string>={};
  const faltam:string[]=[];
  for(const k of validos){const c=cache.get(k);if(c&&c.ate>agora)prontos[k]=c.url;else faltam.push(k)}
  setUrls(prontos);
  if(!faltam.length)return;
  void db.storage.from('avatars').createSignedUrls(faltam,3600).then(({data})=>{
   if(!vivo||!data)return;
   const novos={...prontos};
   for(const item of data){if(item.path&&item.signedUrl){cache.set(item.path,{url:item.signedUrl,ate:agora+3500_000});novos[item.path]=item.signedUrl}}
   setUrls(novos);
  });
  return()=>{vivo=false};
  // eslint-disable-next-line react-hooks/exhaustive-deps
 },[db,chave]);
 return urls;
}

/* Remove uma foto do cache (depois de trocar a própria foto). */
export function esquecerAvatar(key:string|null|undefined){if(key)cache.delete(key)}

const CORES=['#2dd4bf','#a78bfa','#fbbf24','#f472b6','#60a5fa','#4ade80','#fb923c','#22d3ee'];
export const corDe=(id:string)=>{let h=0;for(const c of id)h=(h*31+c.charCodeAt(0))|0;return CORES[Math.abs(h)%CORES.length]};
export const iniciais=(nome:string)=>nome.trim().split(/\s+/).filter(Boolean).slice(0,2).map(p=>p[0]).join('').toUpperCase()||'?';

/* Avatar: foto quando houver; senão as iniciais na cor da pessoa. */
export function Avatar({id,nome,url,size=56,online}:{id:string;nome:string;url?:string;size?:number;online?:boolean}){
 const cor=corDe(id);
 return createElement('span',{className:'tm-avatar',style:{width:size,height:size,fontSize:Math.round(size*.32),
   background:url?'var(--hc-bg-raised)':`linear-gradient(135deg, ${cor}, ${cor}99)`},'aria-hidden':true},
  url?createElement('img',{src:url,alt:''}):iniciais(nome),
  online===undefined?null:createElement('i',{className:`tm-dot${online?' on':''}`}));
}
