/* Komunic: a extensão grava "/newchat?chat=94" como "/newchat/chat/94" (só o
   número do chat; nenhum outro parâmetro). Aqui esse endereço vira nome de tela. */
const ORIGEM='https://app.komunic.net';
const CHAT=/^https:\/\/app\.komunic\.net\/newchat\/chat\/(\d{1,12})$/;
const TELAS:Record<string,string>={'/':'Início','/newchat':'Chat sem conversa aberta','/chat/queue':'Fila','/chat/contacts':'Contatos do chat','/contacts':'Contatos',
 '/gestao-de-atendimentos':'Gestão de atendimentos','/live':'Ao vivo','/peoples':'Pessoas','/integrations':'Integrações','/login':'Login'};
export type LinhaUrl={source_url:string;active_seconds:number|string};
export type Tela={url:string;nome:string;segundos:number};

export function enderecoReal(url:string){
 const m=CHAT.exec(url);
 return m?`${ORIGEM}/newchat?chat=${m[1]}`:url;
}
export function nomeDaTela(url:string){
 const m=CHAT.exec(url);
 if(m)return `Chat ${m[1]}`;
 const caminho=url.slice(ORIGEM.length)||'/';
 return TELAS[caminho]||caminho;
}
export function telasDoKomunic(linhas:LinhaUrl[]):Tela[]{
 const soma=new Map<string,number>();
 for(const l of linhas)if(l.source_url===ORIGEM||l.source_url.startsWith(ORIGEM+'/'))soma.set(l.source_url,(soma.get(l.source_url)||0)+Number(l.active_seconds));
 return [...soma].map(([url,segundos])=>({url,nome:nomeDaTela(url),segundos})).sort((a,b)=>b.segundos-a.segundos);
}
