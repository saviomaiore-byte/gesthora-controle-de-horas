/* Aritmética pura do relatório do dia: sem React, sem Supabase, sem relógio
   próprio. O chamador entrega só os dados do dia (fronteira America/Sao_Paulo,
   um segmento pertence inteiro ao dia do seu raw_start_at). */

export const CORTE_BLOCO_SEGUNDOS = 300;

export type Segmento = {raw_start_at:string; raw_end_at:string; accounted_seconds:number; context_key:string; context_label:string};
export type Registro = {horas_gastas:number; status:string; approval_status:string; tipo:string; projetos?:{nome:string}|null; clientes?:{nome:string}|null};
export type Pausa = {started_at:string; ended_at:string|null};
export type AtividadeV1 = {first_seen_at:string; last_seen_at:string; detected_seconds:number};
export type Bloco = {inicio:string; fim:string; segundos:number};
export type IntervaloSemAtividade = {inicio:string; fim:string; segundos:number};
export type Foco = {contextKey:string; rotulo:string; inicio:string; fim:string; segundos:number; totalNoDia:number};
export type Contexto = {contextKey:string; rotulo:string; segundos:number};
export type Destino = {nome:string; registros:number; segundos:number; parte:number};
export type MetricasDoDia = {
  janela:{inicio:string; fim:string; segundos:number}|null;
  detectadoSegundos:number; registradoSegundos:number; semDestinoSegundos:number;
  aproveitamento:number|null; foraDeAtividadeSegundos:number|null;
  pausas:{quantidade:number; segundos:number};
  blocos:Bloco[]; foco:Foco|null; contextos:Contexto[];
  trocas:number; contextosDistintos:number; destinos:Destino[];
};

const ms=(iso:string)=>Date.parse(iso);
const seg=(n:number)=>Math.max(0,Number(n)||0);

/* Intervalos sem captura entre a primeira e a última atividade do dia, dentro
   da jornada informada. Fora desse envelope não há evidência para distinguir
   inatividade de agente desligado. Pausas explícitas também não entram. */
export function intervalosSemAtividade(segmentos:Segmento[],pausas:Pausa[],day:string,agora:Date=new Date(),minimoSegundos=0):IntervaloSemAtividade[]{
 if(!segmentos.length)return [];
 const jornadaIni=Date.parse(`${day}T07:30:00-03:00`);
 const jornadaFim=Math.min(Date.parse(`${day}T17:48:00-03:00`),agora.getTime());
 const capturas=segmentos.map(s=>[ms(s.raw_start_at),ms(s.raw_end_at)] as [number,number]).filter(([a,b])=>b>a);
 if(!capturas.length)return [];
 const inicio=Math.max(jornadaIni,Math.min(...capturas.map(([a])=>a)));
 const fim=Math.min(jornadaFim,Math.max(...capturas.map(([,b])=>b)));
 if(fim<=inicio)return [];
 const ocupados=[...capturas,...pausas.map(p=>[ms(p.started_at),p.ended_at?ms(p.ended_at):agora.getTime()] as [number,number])]
  .map(([a,b])=>[Math.max(a,inicio),Math.min(b,fim)] as [number,number])
  .filter(([a,b])=>b>a).sort((a,b)=>a[0]-b[0]);
 const lacunas:IntervaloSemAtividade[]=[];
 let cursor=inicio;
 for(const [a,b] of ocupados){
  if(a-cursor>=60000&&a-cursor>minimoSegundos*1000)lacunas.push({inicio:new Date(cursor).toISOString(),fim:new Date(a).toISOString(),segundos:Math.round((a-cursor)/1000)});
  cursor=Math.max(cursor,b);
 }
 return lacunas;
}

export function blocosContinuos(segmentos:Segmento[], corte:number=CORTE_BLOCO_SEGUNDOS):Bloco[]{
  const ordenados=[...segmentos].sort((a,b)=>ms(a.raw_start_at)-ms(b.raw_start_at));
  const blocos:Bloco[]=[];
  let fimMs=0;
  for(const s of ordenados){
    const ini=ms(s.raw_start_at),fim=ms(s.raw_end_at),atual=blocos[blocos.length-1];
    if(atual&&(ini-fimMs)/1000<=corte){
      atual.segundos+=seg(s.accounted_seconds);
      if(fim>fimMs){fimMs=fim;atual.fim=s.raw_end_at}
    }else{
      blocos.push({inicio:s.raw_start_at,fim:s.raw_end_at,segundos:seg(s.accounted_seconds)});
      fimMs=fim;
    }
  }
  return blocos;
}

/* Recorta as pausas na janela e funde sobreposições, para não contar o mesmo
   segundo duas vezes. Pausa aberta termina em min(agora, fim da janela). */
function pausasNaJanela(pausas:Pausa[], iniMs:number, fimMs:number, agora?:Date){
  const limiteAberta=Math.min(agora?agora.getTime():fimMs,fimMs);
  const faixas=pausas
    .map(p=>[Math.max(ms(p.started_at),iniMs),Math.min(p.ended_at?ms(p.ended_at):limiteAberta,fimMs)] as [number,number])
    .filter(([a,b])=>b>a)
    .sort((x,y)=>x[0]-y[0]);
  const fundidas:[number,number][]=[];
  for(const f of faixas){
    const ult=fundidas[fundidas.length-1];
    if(ult&&f[0]<=ult[1])ult[1]=Math.max(ult[1],f[1]);else fundidas.push([f[0],f[1]]);
  }
  return {quantidade:faixas.length,segundos:Math.round(fundidas.reduce((s,[a,b])=>s+(b-a),0)/1000)};
}

export function metricasDoDia(entrada:{segmentos:Segmento[]; registros:Registro[]; pausas:Pausa[]; atividadesV1?:AtividadeV1[]; agora?:Date}):MetricasDoDia{
  const {segmentos,registros,pausas,atividadesV1=[],agora}=entrada;
  const usaV1=segmentos.length===0&&atividadesV1.length>0;

  let janelaIni:string|null=null,janelaFim:string|null=null,detectado=0;
  if(segmentos.length){
    for(const s of segmentos){
      if(janelaIni===null||ms(s.raw_start_at)<ms(janelaIni))janelaIni=s.raw_start_at;
      if(janelaFim===null||ms(s.raw_end_at)>ms(janelaFim))janelaFim=s.raw_end_at;
      detectado+=seg(s.accounted_seconds);
    }
  }else if(usaV1){
    for(const a of atividadesV1){
      if(janelaIni===null||ms(a.first_seen_at)<ms(janelaIni))janelaIni=a.first_seen_at;
      if(janelaFim===null||ms(a.last_seen_at)>ms(janelaFim))janelaFim=a.last_seen_at;
      detectado+=seg(a.detected_seconds);
    }
  }
  const janela=janelaIni!==null&&janelaFim!==null
    ?{inicio:janelaIni,fim:janelaFim,segundos:Math.max(0,Math.round((ms(janelaFim)-ms(janelaIni))/1000))}
    :null;

  const pausasTotal=janela?pausasNaJanela(pausas,ms(janela.inicio),ms(janela.fim),agora):{quantidade:0,segundos:0};

  /* Whitelist: só finalizado + aprovado conta como registrado; qualquer outro valor (enviado, null, futuros) fica de fora. */
  const contados=registros.filter(r=>r.status==='finalizado'&&r.approval_status==='aprovado');
  const registrado=contados.reduce((s,r)=>s+seg(r.horas_gastas)*3600,0);

  const porDestino=new Map<string,{registros:number;segundos:number}>();
  for(const r of contados){
    const nome=r.projetos?.nome||r.clientes?.nome||'Interno';
    const d=porDestino.get(nome)||{registros:0,segundos:0};
    d.registros+=1;d.segundos+=seg(r.horas_gastas)*3600;
    porDestino.set(nome,d);
  }
  const destinos:Destino[]=[...porDestino].map(([nome,d])=>({nome,registros:d.registros,segundos:d.segundos,parte:registrado>0?d.segundos/registrado:0}))
    .sort((a,b)=>b.segundos-a.segundos);

  /* Contextos: a chave identifica, o rótulo mais recente nomeia. */
  const cronologico=[...segmentos].sort((a,b)=>ms(a.raw_start_at)-ms(b.raw_start_at));
  const porContexto=new Map<string,{rotulo:string;segundos:number;segs:Segmento[]}>();
  let trocas=0,anterior:string|null=null;
  for(const s of cronologico){
    const c=porContexto.get(s.context_key)||{rotulo:s.context_label,segundos:0,segs:[]};
    c.rotulo=s.context_label;c.segundos+=seg(s.accounted_seconds);c.segs.push(s);
    porContexto.set(s.context_key,c);
    if(anterior!==null&&anterior!==s.context_key)trocas+=1;
    anterior=s.context_key;
  }
  const contextos:Contexto[]=[...porContexto].map(([contextKey,c])=>({contextKey,rotulo:c.rotulo,segundos:c.segundos}))
    .sort((a,b)=>b.segundos-a.segundos);

  /* Maior foco: o bloco contínuo mais longo dentro de um único contexto. */
  let foco:Foco|null=null;
  for(const [contextKey,c] of porContexto){
    for(const b of blocosContinuos(c.segs)){
      if(foco===null||b.segundos>foco.segundos)foco={contextKey,rotulo:c.rotulo,inicio:b.inicio,fim:b.fim,segundos:b.segundos,totalNoDia:c.segundos};
    }
  }

  return {
    janela,
    detectadoSegundos:detectado,
    registradoSegundos:registrado,
    semDestinoSegundos:Math.max(0,detectado-registrado),
    // aproveitamento acima de 1 é informação (registrado além do capturado); semDestino negativo não faria sentido, por isso só ele é limitado a 0.
    aproveitamento:detectado>0?registrado/detectado:null,
    foraDeAtividadeSegundos:janela?Math.max(0,janela.segundos-detectado-pausasTotal.segundos):null,
    pausas:pausasTotal,
    blocos:blocosContinuos(segmentos),
    foco,
    contextos,
    trocas,
    contextosDistintos:porContexto.size,
    destinos,
  };
}
