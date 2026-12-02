/* Operando ou visualizando. Especificação: docs/superpowers/specs/2026-11-25-operando-*. */
import {chaveBase} from './productivity.ts';

export type LinhaOperacao={context_key:string;source_url:string;measured_seconds:number|string;operated_seconds:number|string};
export type Medida={medido:number;operado:number};
export type Divisao={operando:number;visualizando:number;parcial:boolean};

function agrupar(linhas:LinhaOperacao[],de:(l:LinhaOperacao)=>string){
 const m=new Map<string,Medida>();
 for(const l of linhas){
  const k=de(l);
  if(!k)continue;
  const a=m.get(k)||{medido:0,operado:0};
  m.set(k,{medido:a.medido+Number(l.measured_seconds),operado:a.operado+Number(l.operated_seconds)});
 }
 return m;
}
export const porChave=(l:LinhaOperacao[])=>agrupar(l,x=>chaveBase(x.context_key));
export const porUrl=(l:LinhaOperacao[])=>agrupar(l,x=>x.source_url);
export const total=(l:LinhaOperacao[]):Medida=>agrupar(l,()=>'t').get('t')||{medido:0,operado:0};

/* Medido cobre quase tudo (ou passa, por pausas do agente): reparte o tempo já
   mostrado, e a soma fecha. Cobre só parte do dia: mostra o medido. */
export function dividir(mostrado:number,m:Medida|undefined):Divisao|null{
 if(!m||m.medido<60||mostrado<60)return null;
 const parcial=m.medido<mostrado*.9,base=parcial?m.medido:mostrado;
 const operando=Math.round(base*Math.min(1,m.operado/m.medido));
 return {operando,visualizando:Math.round(base)-operando,parcial};
}
