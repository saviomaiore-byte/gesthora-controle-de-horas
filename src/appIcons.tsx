import {useEffect,useState} from 'react';
import type {ReactNode} from 'react';
import type {SupabaseClient} from '@supabase/supabase-js';
import {isExtension} from './extension';
import './appIcons.css';

/* Ícone de origem de um registro (aplicativo ou site) no lugar da inicial.
   Ordem: biblioteca embutida (desenhos próprios, nada sai do computador) →
   ícone do site no cache do próprio navegador (só dentro da extensão, pela
   permissão `favicon`, sem rede) → a inicial de antes. */

/* manual: escolhida pela pessoa no formulário (apontamento_origens), não pela coleta. */
export type Origem={app?:string|null;contextKey?:string|null;manual?:boolean};

type Desenho={bg:string;fg?:string;round?:boolean;svg:ReactNode};

/* Desenhos simplificados em 24×24, só formas e cores de referência. */
const D:Record<string,Desenho>={
 edge:{bg:'#0a1f30',round:true,svg:<>
  <defs><linearGradient id="ai-edge" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stopColor="#1fa1e8"/><stop offset=".55" stopColor="#1c7fd6"/><stop offset="1" stopColor="#4fc35c"/></linearGradient></defs>
  <circle cx="12" cy="12" r="9" fill="url(#ai-edge)"/>
  <path fill="#0a1f30" d="M6.6 13.6c0-3.3 2.8-5.6 6.1-5.6 3 0 5 1.8 5 3.7 0 1.1-.8 1.9-1.9 1.9h-5.2c.3 2.3 2.4 3.6 4.9 3.6 1.3 0 2.5-.3 3.4-.9-1.4 2.2-3.9 3.6-6.6 3.6-3.2 0-5.7-2.4-5.7-6.3z"/>
  <path fill="#5fd3ff" d="M10.5 11.6c.3-1.3 1.3-2 2.4-2s2 .7 2.2 2z" opacity=".9"/>
 </>},
 chrome:{bg:'#ffffff',round:true,svg:<>
  <path fill="#db4437" d="M12 3a9 9 0 0 1 7.8 4.5H12a4.5 4.5 0 0 0-4.1 2.6L4.6 6.4A9 9 0 0 1 12 3z"/>
  <path fill="#0f9d58" d="M4.6 6.4l3.9 6.8a4.5 4.5 0 0 0 4.4 3.3l-3.6 6.3A9 9 0 0 1 4.6 6.4z"/>
  <path fill="#ffcd40" d="M19.8 7.5A9 9 0 0 1 9.3 22.8l3.9-6.8a4.5 4.5 0 0 0 2.7-6.1z"/>
  <circle cx="12" cy="12" r="3.6" fill="#fff"/><circle cx="12" cy="12" r="2.8" fill="#4285f4"/>
 </>},
 firefox:{bg:'#20123a',round:true,svg:<>
  <circle cx="12" cy="12" r="8.5" fill="#ff7139"/><path fill="#9059ff" d="M12 6.5a5.5 5.5 0 1 0 5.4 6.6c-.9 1-2.2 1.6-3.6 1.6a3.9 3.9 0 0 1-1.8-7.4c0-.3 0-.6 0-.8z"/>
 </>},
 vscode:{bg:'#0d2236',svg:<>
  <path fill="#2489ca" d="M17 3.5 9.3 10.4 5.6 7.6 4 8.4v7.2l1.6.8 3.7-2.8 7.7 6.9 3-1.5V5z"/>
  <path fill="#0d2236" d="M17 8v8l-5.2-4z"/><path fill="#1070b3" d="M5.6 9.6 8 12l-2.4 2.4z"/>
 </>},
 excel:{bg:'#107c41',svg:<path fill="#fff" d="M7 6.5h2.6l2.4 3.9 2.4-3.9H17l-3.7 5.5 3.9 5.5h-2.6L12 13.4 9.4 17.5H6.8l3.9-5.5z"/>},
 word:{bg:'#185abd',svg:<path fill="#fff" d="M5.5 6.5h2.2l1.5 7.3 1.8-7.3h2l1.8 7.3 1.5-7.3h2.2l-2.6 11h-2.1L12 10.4l-1.8 7.1H8.1z"/>},
 powerpoint:{bg:'#c43e1c',svg:<path fill="#fff" d="M8 6.5h4.6a3.7 3.7 0 0 1 0 7.4h-2.4v3.6H8zm2.2 2v3.4h2.2a1.7 1.7 0 0 0 0-3.4z"/>},
 outlook:{bg:'#0a5fb4',svg:<>
  <rect x="11" y="7" width="9" height="10" rx="1" fill="#50a9f0"/><path fill="#0a5fb4" d="M11 8.2l4.5 3 4.5-3v1.4l-4.5 3-4.5-3z"/>
  <rect x="3.5" y="6" width="9.5" height="12" rx="1.2" fill="#0f78d4"/>
  <ellipse cx="8.25" cy="12" rx="2.6" ry="3.1" fill="none" stroke="#fff" strokeWidth="1.6"/>
 </>},
 teams:{bg:'#4b53bc',svg:<>
  <circle cx="17" cy="7.5" r="2" fill="#7b83eb"/><rect x="14.5" y="10" width="5.5" height="7" rx="2" fill="#7b83eb"/>
  <rect x="4" y="6.5" width="11" height="11" rx="1.4" fill="#fff"/><path fill="#4b53bc" d="M6.5 9h6v1.8h-2.1v5.2H8.6v-5.2H6.5z"/>
 </>},
 notepad:{bg:'#1f6fb2',svg:<>
  <rect x="6" y="4" width="12" height="16" rx="1.5" fill="#e8f3fb"/>
  <path stroke="#1f6fb2" strokeWidth="1.3" strokeLinecap="round" d="M8.5 9h7M8.5 12h7M8.5 15h4.5"/>
 </>},
 powershell:{bg:'#012456',svg:<path fill="none" stroke="#fff" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" d="M7 8l4.5 4L7 16M12.5 16.5H17"/>},
 terminal:{bg:'#1b1b1b',svg:<path fill="none" stroke="#e6e6e6" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" d="M6.5 8.5 10 12l-3.5 3.5M12 16h5.5"/>},
 explorer:{bg:'#3b2f0b',svg:<>
  <path fill="#f8c33c" d="M3.5 7.5A1.5 1.5 0 0 1 5 6h4l1.6 1.8H19a1.5 1.5 0 0 1 1.5 1.5V17A1.5 1.5 0 0 1 19 18.5H5A1.5 1.5 0 0 1 3.5 17z"/>
  <path fill="#ffd96a" d="M3.5 10h17v7A1.5 1.5 0 0 1 19 18.5H5A1.5 1.5 0 0 1 3.5 17z"/>
 </>},
 acrobat:{bg:'#b30b00',svg:<path fill="#fff" d="M12 4.5c.9 0 1.2.8 1 2-.3 1.5-1 3.4-1.9 5.3 1 1.7 2.3 3 3.6 3.6 1.6-.2 3.3-.2 3.8.5.4.6 0 1.4-1.2 1.4-1.1 0-2.2-.5-3.2-1.2-1.8.4-3.7 1-5.3 1.8-1.2 2.1-2.4 3.4-3.4 3.4-.8 0-1.1-.7-.8-1.5.4-1 1.8-2 3.6-2.9.8-1.6 1.6-3.5 2.2-5.4-.6-1.6-.9-3.1-.6-4.1.2-.6.6-.9 1.2-.9zm-.4 9.2-.9 2 2-.6c-.4-.4-.8-.9-1.1-1.4z"/>},
 whatsapp:{bg:'#0d3a2a',round:true,svg:<>
  <path fill="#25d366" d="M12 3.5a8.5 8.5 0 0 0-7.3 12.9L3.5 20.5l4.2-1.1A8.5 8.5 0 1 0 12 3.5z"/>
  <path fill="#fff" d="M9.3 7.8c.2 0 .4 0 .6.4l.8 1.8c.1.2 0 .4-.1.6l-.5.6c-.1.1-.2.3 0 .5.4.8 1 1.5 1.7 2 .5.4 1 .6 1.3.8.2.1.4 0 .5-.1l.7-.8c.2-.2.4-.2.6-.1l1.7.8c.2.1.4.2.4.4 0 .4-.1 1.1-.6 1.5-.5.5-1.4.8-2.3.6-1.2-.3-2.6-1-3.7-2.1-1.3-1.2-2.1-2.6-2.4-3.6-.3-1 .1-1.9.6-2.4.3-.3.6-.4.7-.4z"/>
 </>},
 claude:{bg:'#3a1f17',svg:<path fill="#d97757" d="M12 3.5l1.2 5.4 3.9-3.9-2.2 5 5.6-.6-5.1 2.4 4.6 3.2-5.5-1.1 1.6 5.3-3.3-4.5-.8 5.6-1.4-5.4-3.6 4.2 1.9-5.2-5.5 1.3 4.9-2.8-4.9-2.9 5.5 1.1L7.3 4.6l3.6 4.3z"/>},
 chatgpt:{bg:'#0f0f0f',round:true,svg:<g fill="none" stroke="#fff" strokeWidth="1.4" strokeLinejoin="round">
  <path d="M12 5.2 16.6 7.8v5.3"/><path d="M18.3 10 18.3 15.3 13.7 18"/><path d="M15.2 19 10.6 21.6"/>
  <path d="M12 18.8 7.4 16.2v-5.3"/><path d="M5.7 14 5.7 8.7 10.3 6"/><path d="M8.8 5 13.4 2.4"/>
  <circle cx="12" cy="12" r="2.4"/>
 </g>},
 google:{bg:'#ffffff',round:true,svg:<>
  <path fill="#4285f4" d="M20.6 12.2c0-.6-.1-1.2-.2-1.8H12v3.4h4.8a4.1 4.1 0 0 1-1.8 2.7v2.2h2.9c1.7-1.6 2.7-3.9 2.7-6.5z"/>
  <path fill="#34a853" d="M12 21c2.4 0 4.5-.8 5.9-2.2L15 16.6c-.8.5-1.8.9-3 .9-2.3 0-4.3-1.6-5-3.7H4v2.3A9 9 0 0 0 12 21z"/>
  <path fill="#fbbc05" d="M7 13.8a5.4 5.4 0 0 1 0-3.5V8H4a9 9 0 0 0 0 8.1z"/>
  <path fill="#ea4335" d="M12 6.6c1.3 0 2.5.5 3.4 1.3L18 5.4A9 9 0 0 0 4 8l3 2.3c.7-2.1 2.7-3.7 5-3.7z"/>
 </>},
 gmail:{bg:'#ffffff',svg:<>
  <path fill="#4285f4" d="M4 8v9a1 1 0 0 0 1 1h2.5v-7.5z"/><path fill="#34a853" d="M20 8v9a1 1 0 0 1-1 1h-2.5v-7.5z"/>
  <path fill="#ea4335" d="M7.5 10.5 12 13.8l4.5-3.3V6.8L12 10.1 7.5 6.8z"/>
  <path fill="#c5221f" d="M4 7.5V8l3.5 2.5V6.8L6.4 6A1.5 1.5 0 0 0 4 7.5z"/><path fill="#fbbc04" d="M20 7.5V8l-3.5 2.5V6.8l1.1-.8A1.5 1.5 0 0 1 20 7.5z"/>
 </>},
 github:{bg:'#171515',round:true,svg:<path fill="#fff" d="M12 4a8 8 0 0 0-2.5 15.6c.4.1.5-.2.5-.4v-1.4c-2.2.5-2.7-1-2.7-1-.4-.9-.9-1.2-.9-1.2-.7-.5.1-.5.1-.5.8.1 1.2.8 1.2.8.7 1.2 1.9.9 2.4.7.1-.5.3-.9.5-1.1-1.8-.2-3.6-.9-3.6-4 0-.9.3-1.6.8-2.1-.1-.2-.4-1 .1-2.1 0 0 .7-.2 2.2.8a7.5 7.5 0 0 1 4 0c1.5-1 2.2-.8 2.2-.8.4 1.1.2 1.9.1 2.1.5.6.8 1.3.8 2.1 0 3.1-1.9 3.8-3.6 4 .3.3.5.8.5 1.5v2.2c0 .2.1.5.6.4A8 8 0 0 0 12 4z"/>},
 supabase:{bg:'#1c1c1c',svg:<>
  <path fill="#3ecf8e" d="M13 3.5 5.2 13.4c-.5.6 0 1.4.7 1.4H12l-1 5.7 7.8-9.9c.5-.6 0-1.4-.7-1.4H12z"/>
 </>},
 vercel:{bg:'#000000',svg:<path fill="#fff" d="M12 5.5 19.5 18.5h-15z"/>},
 youtube:{bg:'#ffffff',svg:<><rect x="3" y="6.5" width="18" height="11" rx="3.5" fill="#ff0000"/><path fill="#fff" d="M10.2 9.4v5.2l4.5-2.6z"/></>},
 linkedin:{bg:'#0a66c2',svg:<path fill="#fff" d="M6.5 9.8h2.4V17.5H6.5zM7.7 6a1.4 1.4 0 1 1 0 2.8 1.4 1.4 0 0 1 0-2.8zM10.6 9.8h2.3v1.1c.3-.6 1.1-1.3 2.4-1.3 2.5 0 3 1.6 3 3.8v4.1h-2.4v-3.6c0-.9 0-2-1.2-2s-1.4.9-1.4 1.9v3.7h-2.4z"/>},
 cursor:{bg:'#0e0e0e',svg:<>
  <path fill="#7a7a7a" d="M12 3.5 19.4 7.8v8.4L12 20.5 4.6 16.2V7.8z"/><path fill="#dcdcdc" d="M12 3.5 19.4 7.8 12 12z"/>
  <path fill="#fff" d="M4.6 7.8 12 12l7.4-4.2L12 20.5z" opacity=".55"/>
 </>},
 sql:{bg:'#2b2b2b',svg:<g fill="none" stroke="#d9d9d9" strokeWidth="1.5">
  <ellipse cx="12" cy="7" rx="6" ry="2.4"/><path d="M6 7v10c0 1.3 2.7 2.4 6 2.4s6-1.1 6-2.4V7M6 12c0 1.3 2.7 2.4 6 2.4s6-1.1 6-2.4"/>
 </g>},
 hourcounter:{bg:'#062a2c',svg:<g fill="none" stroke="#06e1e3" strokeWidth="1.7" strokeLinecap="round">
  <circle cx="12" cy="13" r="6.5"/><path d="M12 9.5V13l2.5 1.6M10 3.8h4M12 3.8v2.7"/>
 </g>},
 /* SPED (Receita Federal): selo azul com a sigla do módulo. */
 spedecf:{bg:'#0b4f8a',svg:<>
  <rect x="3.5" y="16.6" width="17" height="1.8" rx=".9" fill="#f5c400"/>
  <text x="12" y="13.6" textAnchor="middle" fontFamily="Arial, Helvetica, sans-serif" fontWeight="800" fontSize="7.2" fill="#fff" letterSpacing=".2">ECF</text>
  <text x="12" y="7.4" textAnchor="middle" fontFamily="Arial, Helvetica, sans-serif" fontWeight="700" fontSize="3.6" fill="#9fd0ff" letterSpacing=".4">SPED</text>
 </>},
 /* TOTVS (Feedz virou TOTVS RH): círculo marinho com o recorte em lente. */
 totvs:{bg:'#ffffff',round:true,svg:<path fill="#002030" fillRule="evenodd" d="M12 3.2a8.8 8.8 0 1 1 0 17.6 8.8 8.8 0 0 1 0-17.6zM3.9 12c2.1-2.6 5-4 8.1-4s6 1.4 8.1 4c-2.1 2.6-5 4-8.1 4s-6-1.4-8.1-4z"/>},
 microsoft:{bg:'#ffffff',svg:<>
  <rect x="4.5" y="4.5" width="7" height="7" fill="#f25022"/><rect x="12.5" y="4.5" width="7" height="7" fill="#7fba00"/>
  <rect x="4.5" y="12.5" width="7" height="7" fill="#00a4ef"/><rect x="12.5" y="12.5" width="7" height="7" fill="#ffb900"/>
 </>},
};

const NOME:Record<string,string>={edge:'Microsoft Edge',chrome:'Google Chrome',firefox:'Firefox',vscode:'Visual Studio Code',excel:'Excel',word:'Word',
 powerpoint:'PowerPoint',outlook:'Outlook',teams:'Microsoft Teams',notepad:'Bloco de notas',powershell:'PowerShell',terminal:'Terminal',
 explorer:'Explorador de arquivos',acrobat:'Adobe Acrobat',whatsapp:'WhatsApp',claude:'Claude',chatgpt:'ChatGPT',google:'Google',gmail:'Gmail',
 github:'GitHub',supabase:'Supabase',vercel:'Vercel',youtube:'YouTube',linkedin:'LinkedIn',cursor:'Cursor',sql:'SQL Server',
 hourcounter:'GestHora',microsoft:'Microsoft',spedecf:'SPED ECF',totvs:'TOTVS RH (Feedz)'};

/* Processo do Windows (context_key 'app:<exe>') → desenho. */
const POR_EXE:Record<string,string>={
 'msedge.exe':'edge','chrome.exe':'chrome','firefox.exe':'firefox','code.exe':'vscode','excel.exe':'excel','winword.exe':'word',
 'powerpnt.exe':'powerpoint','outlook.exe':'outlook','olk.exe':'outlook','ms-teams.exe':'teams','teams.exe':'teams',
 'notepad.exe':'notepad','powershell.exe':'powershell','pwsh.exe':'powershell','windowsterminal.exe':'terminal','cmd.exe':'terminal',
 'explorer.exe':'explorer','acrobat.exe':'acrobat','acrord32.exe':'acrobat','whatsapp.exe':'whatsapp','claude.exe':'claude',
 'chatgpt.exe':'chatgpt','cursor.exe':'cursor','ssms.exe':'sql','spedecf.exe':'spedecf',
};
/* Domínio (context_key 'site:<host>') → desenho; casa o domínio ou subdomínio. */
const POR_SITE:[string,string][]=[
 ['claude.ai','claude'],['anthropic.com','claude'],['chatgpt.com','chatgpt'],['openai.com','chatgpt'],['whatsapp.com','whatsapp'],
 ['mail.google.com','gmail'],['google.com','google'],['youtube.com','youtube'],['github.com','github'],['supabase.com','supabase'],
 ['supabase.co','supabase'],['vercel.app','vercel'],['vercel.com','vercel'],['linkedin.com','linkedin'],['outlook.office.com','outlook'],
 ['outlook.live.com','outlook'],['teams.microsoft.com','teams'],['office.com','microsoft'],['microsoft.com','microsoft'],
 ['live.com','microsoft'],['feedz.com.br','totvs'],['totvs.com','totvs'],['totvs.app','totvs'],['sharepoint.com','microsoft'],['acrobat.adobe.com','acrobat'],['localhost','hourcounter'],
];
/* activity_daily.app (lista fechada da coleta) → desenho. */
const POR_APP:Record<string,string>={Edge:'edge',Chrome:'chrome',Firefox:'firefox',ChatGPT:'chatgpt',Claude:'claude',Cursor:'cursor'};
/* Palavras no título — também serve para registros manuais e de cronômetro. */
const POR_TITULO:[RegExp,string][]=[
 [/visual studio code|\bvs ?code\b/i,'vscode'],[/\bexcel\b|\.xlsx?\b|\.csv\b/i,'excel'],[/\bpowerpoint\b|\.pptx?\b/i,'powerpoint'],
 [/\bword\b|\.docx?\b/i,'word'],[/\boutlook\b|caixa de entrada/i,'outlook'],[/\bteams\b/i,'teams'],[/whats ?app/i,'whatsapp'],
 [/\bclaude\b/i,'claude'],[/chat ?gpt|openai/i,'chatgpt'],[/acrobat|\.pdf\b/i,'acrobat'],[/powershell/i,'powershell'],
 [/bloco de notas|notepad/i,'notepad'],[/supabase/i,'supabase'],[/github/i,'github'],[/vercel/i,'vercel'],[/youtube/i,'youtube'],
 [/linkedin/i,'linkedin'],[/gmail/i,'gmail'],[/google|accounts\.google/i,'google'],[/microsoft edge|\bedge\b/i,'edge'],
 [/\bchrome\b/i,'chrome'],[/firefox/i,'firefox'],[/explorador de arquivos|file explorer/i,'explorer'],[/sql server|\bssms\b/i,'sql'],
 [/feedz|totvs/i,'totvs'],[/sped ?ecf|escritura[cç][aã]o cont[aá]bil fiscal/i,'spedecf'],[/(?:hour[ -]?counter|gesthora)/i,'hourcounter'],[/\bmicrosoft\b/i,'microsoft'],
];

function hostDe(contextKey?:string|null){
 return contextKey?.startsWith('site:')?contextKey.slice(5).toLowerCase():'';
}

export function resolverIcone(titulo:string,origem?:Origem):{id:string|null;host:string}{
 const key=origem?.contextKey||'';
 const host=hostDe(key);
 if(key.startsWith('app:')){
  const exe=key.slice(4).split(':')[0].toLowerCase();
  if(POR_EXE[exe])return {id:POR_EXE[exe],host};
 }
 if(key.startsWith('project:hour-counter'))return {id:'hourcounter',host};
 if(host){
  const achado=POR_SITE.find(([d])=>host===d||host.endsWith('.'+d));
  if(achado)return {id:achado[1],host};
  /* Site desconhecido: o cache de favicons do navegador cobre melhor que palavras do título. */
  if(isExtension)return {id:null,host};
 }
 if(origem?.app&&POR_APP[origem.app])return {id:POR_APP[origem.app],host};
 const porTitulo=POR_TITULO.find(([re])=>re.test(titulo));
 return {id:porTitulo?porTitulo[1]:null,host};
}

/* chrome-extension://<id>/_favicon/: ícone que o navegador já guardou, sem rede. */
function faviconUrl(host:string){
 const api=(globalThis as {chrome?:{runtime?:{getURL?:(p:string)=>string}}}).chrome;
 const getURL=api?.runtime?.getURL;
 if(!isExtension||!getURL||!host)return '';
 return getURL(`/_favicon/?pageUrl=${encodeURIComponent(`https://${host}/`)}&size=32`);
}

export function AppIcon({titulo,origem,cor,className}:{titulo:string;origem?:Origem;cor:string;className?:string}){
 const {id,host}=resolverIcone(titulo,origem);
 const [semFavicon,setSemFavicon]=useState(false);
 useEffect(()=>setSemFavicon(false),[host]);
 const desenho=id?D[id]:null;
 const classe=`rg-appic${className?' '+className:''}`;
 if(desenho)return <span className={`${classe} ai-icon${desenho.round?' round':''}`} style={{background:desenho.bg}} title={NOME[id!]} aria-label={NOME[id!]} role="img">
  <svg viewBox="0 0 24 24" aria-hidden="true">{desenho.svg}</svg>
 </span>;
 const fav=!semFavicon?faviconUrl(host):'';
 if(fav)return <span className={`${classe} ai-icon ai-fav`} title={host} aria-label={host} role="img">
  {/* O navegador devolve um globo genérico quando não tem o ícone; serve igual. */}
  <img src={fav} alt="" width={16} height={16} onError={()=>setSemFavicon(true)}/>
 </span>;
 return <span className={classe} style={{color:cor,background:`color-mix(in srgb, ${cor} 10%, transparent)`,borderColor:`color-mix(in srgb, ${cor} 25%, transparent)`}}>
  {(titulo[0]||'?').toUpperCase()}</span>;
}

/* Origem dos registros da coleta: a chave de contexto diz se veio de um site
   ('site:<host>') ou de um programa ('app:<exe>'). Fica em activity_daily
   (coleta diária) ou project_activity_buckets (coleta por projeto). Consulta
   em lotes para a URL não estourar; falha aqui só deixa a inicial no lugar. */
export function useOrigens(db:SupabaseClient,ids:string[],versao=0){
 const [origens,setOrigens]=useState<Map<string,Origem>>(new Map());
 const chave=ids.join(',');
 useEffect(()=>{
  if(!ids.length){setOrigens(new Map());return}
  let vivo=true;
  void (async()=>{
   const mapa=new Map<string,Origem>();
   for(let i=0;i<ids.length;i+=120){
    const lote=ids.slice(i,i+120);
    const [daily,buckets,splits,manuais]=await Promise.all([
     db.from('activity_daily').select('apontamento_id,app,context_key').in('apontamento_id',lote),
     db.from('project_activity_buckets').select('apontamento_id,context_key').in('apontamento_id',lote),
     db.from('activity_capture_splits').select('child_entry_id,context_key').in('child_entry_id',lote),
     db.from('apontamento_origens').select('apontamento_id,contexto').in('apontamento_id',lote),
    ]);
    for(const r of (daily.data||[]) as {apontamento_id:string;app:string|null;context_key:string|null}[])
     mapa.set(r.apontamento_id,{app:r.app,contextKey:r.context_key});
    for(const r of (buckets.data||[]) as {apontamento_id:string;context_key:string|null}[])
     if(!mapa.has(r.apontamento_id))mapa.set(r.apontamento_id,{contextKey:r.context_key});
    // Registrado pela revisão: o título pode não citar o programa.
    for(const r of (splits.data||[]) as {child_entry_id:string;context_key:string}[])
     if(!mapa.has(r.child_entry_id))mapa.set(r.child_entry_id,{contextKey:r.context_key});
    for(const r of (manuais.data||[]) as {apontamento_id:string;contexto:string}[])
     if(!mapa.has(r.apontamento_id))mapa.set(r.apontamento_id,{contextKey:r.contexto,manual:true});
   }
   if(vivo)setOrigens(mapa);
  })();
  return()=>{vivo=false};
  // eslint-disable-next-line react-hooks/exhaustive-deps
 },[db,chave,versao]);
 return origens;
}

/* Opções do formulário: um programa ou site por desenho da biblioteca, mais
   "outro site" digitado. O valor é a mesma chave da coleta ('app:<exe>' ou
   'site:<host>'), então o ícone sai igual ao de um registro coletado. */
const SEM_OPCAO=new Set(['hourcounter','microsoft','google']);
function primeiras(pares:[string,string][]){
 const vistos=new Set<string>();
 return pares.filter(([,id])=>!SEM_OPCAO.has(id)&&!vistos.has(id)&&!!vistos.add(id));
}
export const PROGRAMAS=primeiras(Object.entries(POR_EXE)).map(([exe,id])=>({valor:`app:${exe}`,nome:NOME[id]}))
 .sort((a,b)=>a.nome.localeCompare(b.nome,'pt-BR'));
export const SITES=primeiras(POR_SITE).map(([host,id])=>({valor:`site:${host}`,nome:`${NOME[id]} · ${host}`}))
 .sort((a,b)=>a.nome.localeCompare(b.nome,'pt-BR'));
const CONHECIDAS=new Set([...PROGRAMAS,...SITES].map(o=>o.valor));

/* Chave da coleta → formato aceito em apontamento_origens: 'app:code.exe:<hash
   da janela>' vira 'app:code.exe'; outras origens (projeto etc.) viram ''. */
export function chaveSimples(chave?:string|null){
 if(!chave)return '';
 if(chave.startsWith('app:')){const exe=chave.slice(4).split(':')[0].toLowerCase();return /^[a-z0-9._-]+\.exe$/.test(exe)?`app:${exe}`:''}
 if(chave.startsWith('site:'))return chaveDeSite(chave.slice(5));
 return '';
}

/* Endereço digitado → 'site:<host>' (sem protocolo, caminho ou www.); '' se inválido. */
export function chaveDeSite(texto:string){
 const t=texto.trim().toLowerCase();
 if(!t)return '';
 let host='';
 try{host=new URL(/^[a-z]+:\/\//.test(t)?t:`https://${t}`).hostname}catch{return ''}
 host=host.replace(/^www\./,'');
 return /^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$/.test(host)&&host.length<=170?`site:${host}`:'';
}

/* Seletor do formulário de registro. value: '' (nenhum) ou a chave. */
export function OrigemPicker({value,onChange,titulo}:{value:string;onChange:(v:string)=>void;titulo:string}){
 const outroInicial=!!value&&!CONHECIDAS.has(value);
 const [outro,setOutro]=useState(outroInicial);
 const [texto,setTexto]=useState(outroInicial?hostDe(value):'');
 return <div className="ai-picker">
  <AppIcon titulo={titulo} origem={value?{contextKey:value}:undefined} cor="var(--hc-accent-bright)"/>
  <select className="rg-in" value={outro?'outro':value} onChange={ev=>{
   const v=ev.target.value;
   if(v==='outro'){setOutro(true);onChange(chaveDeSite(texto));return}
   setOutro(false);onChange(v);
  }}>
   <option value="">Nenhum</option>
   <optgroup label="Programas">{PROGRAMAS.map(o=><option key={o.valor} value={o.valor}>{o.nome}</option>)}</optgroup>
   <optgroup label="Sites">{SITES.map(o=><option key={o.valor} value={o.valor}>{o.nome}</option>)}</optgroup>
   <option value="outro">Outro site…</option>
  </select>
  {outro&&<input className="rg-in" type="text" maxLength={200} value={texto} placeholder="ex.: app.empresa.com.br"
   onChange={ev=>{setTexto(ev.target.value);onChange(chaveDeSite(ev.target.value))}}/>}
  {outro&&texto.trim()&&!chaveDeSite(texto)&&<small className="rg-muted">Endereço inválido: o registro fica sem site.</small>}
 </div>;
}
