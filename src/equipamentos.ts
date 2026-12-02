/* Regras da tela Equipamentos, sem React: agrupar por pessoa, agrupar iguais e
   dizer o que falta preencher. */
export type Status='estoque'|'uso'|'manutencao'|'baixado';
export type Equipamento={
 id:string;nome:string;tipo:string|null;marca_modelo:string|null;numero_serie:string|null;patrimonio:string|null;observacao:string|null;
 status:Status;responsavel_id:string|null;responsavel_nome:string|null;department_id:string|null;updated_at:string;
 departments:{name:string}|null;
};

const ORDEM=['notebook','desktop','monitor','mouse','teclado','headset'];
const A_CONFERIR=/\s*\(modelo a conferir\)/i;
const comparar=(a:string,b:string)=>a.localeCompare(b,'pt-BR',{sensitivity:'base'});
const posicao=(e:Equipamento)=>{const i=ORDEM.indexOf((e.tipo||'').toLocaleLowerCase('pt-BR'));return i<0?ORDEM.length:i};
const semAviso=(v:string|null)=>(v||'').replace(A_CONFERIR,'').trim();

/* Só o que a pessoa reconhece: sem código USB, "M/N" e avisos internos. */
export function modeloLimpo(e:Equipamento){
 const m=semAviso(e.marca_modelo).replace(/\s*\([0-9A-F]{4}:[0-9A-F]{4}\)/i,'').replace(/\s*·\s*[MP]\/N\s+/i,' ').trim()||semAviso(e.nome);
 return !m||comparar(m,e.tipo||'')===0?'modelo não informado':m;
}

/* Mouse, teclado e headset não cobram S/N (pedido de 24/11/2026). */
export const temSerie=(e:Equipamento)=>!['mouse','teclado','headset'].includes((e.tipo||'').trim().toLocaleLowerCase('pt-BR'));

export function pendencias(e:Equipamento):string[]{
 if(e.status==='baixado')return [];
 const r:string[]=[];
 if(/conferir se existe/i.test(e.observacao||''))r.push('conferir se existe');
 if(!e.marca_modelo?.trim()||A_CONFERIR.test(e.marca_modelo))r.push('falta modelo');
 if(temSerie(e)&&!e.numero_serie?.trim())r.push('falta S/N');
 return r;
}

const ordenar=(l:Equipamento[])=>[...l].sort((a,b)=>posicao(a)-posicao(b)||comparar(a.tipo||'',b.tipo||'')||comparar(modeloLimpo(a),modeloLimpo(b))||comparar(a.numero_serie||'',b.numero_serie||''));

export type Pessoa={chave:string;nome:string;setor:string|null;itens:Equipamento[]};
export function porPessoa(itens:Equipamento[]):Pessoa[]{
 const m=new Map<string,Pessoa>();
 for(const e of ordenar(itens.filter(i=>i.status==='uso'))){
  const nome=e.responsavel_nome||'Sem responsável';
  const chave=e.responsavel_id||`nome:${nome}`;
  const p=m.get(chave);
  if(p){p.itens.push(e);p.setor=p.setor||e.departments?.name||null}
  else m.set(chave,{chave,nome,setor:e.departments?.name||null,itens:[e]});
 }
 return [...m.values()].sort((a,b)=>comparar(a.nome,b.nome));
}

export type Grupo={chave:string;tipo:string;modelo:string;itens:Equipamento[]};
export function grupos(itens:Equipamento[],status:Status):Grupo[]{
 const m=new Map<string,Grupo>();
 for(const e of ordenar(itens.filter(i=>i.status===status))){
  const tipo=e.tipo||'Outros',modelo=modeloLimpo(e),chave=`${tipo}|${modelo}`.toLocaleLowerCase('pt-BR');
  const g=m.get(chave);
  if(g)g.itens.push(e);else m.set(chave,{chave,tipo,modelo,itens:[e]});
 }
 return [...m.values()];
}
