/* Resumo do dia em frases. Módulo puro: só recebe as métricas já medidas e
   monta texto a partir delas. Nenhuma frase afirma o que as métricas não
   contêm; frase sem dado correspondente é omitida (nunca zero ou ressalva). */
import type {MetricasDoDia} from './dayMetrics';

/* Bandas do adjetivo de abertura. Cada faixa vale para valores menores que
   `ate` (limite superior exclusivo); a última é aberta. Os limites são
   escolhas de redação sobre valores medidos, e ficam todos aqui. */
export const FAIXAS_DE_ADJETIVO = {
  /* duração da janela de captura, em segundos */
  duracao:[
    {ate:2*3600,rotulo:'curto'},
    {ate:6*3600,rotulo:'regular'},
    {ate:Infinity,rotulo:'longo'},
  ],
  /* participação do maior destino no tempo registrado (0 a 1) */
  participacao:[
    {ate:0.4,rotulo:'distribuído'},
    {ate:0.7,rotulo:'dividido'},
    {ate:Infinity,rotulo:'concentrado'},
  ],
} as const;

const faixa=(faixas:readonly {ate:number;rotulo:string}[],valor:number)=>
  (faixas.find(f=>valor<f.ate)||faixas[faixas.length-1]).rotulo;

export function duracao(segundos:number):string{
  const s=Math.max(0,Math.round(segundos));
  if(s>=3600){
    const h=Math.floor(s/3600),m=Math.floor((s%3600)/60);
    return `${h}h${String(m).padStart(2,'0')}`;
  }
  if(s>=60)return `${Math.floor(s/60)}min`;
  return `${s}s`;
}

const hora=(iso:string)=>new Intl.DateTimeFormat('pt-BR',{hour:'2-digit',minute:'2-digit',hour12:false,timeZone:'America/Sao_Paulo'}).format(new Date(iso));
const pct=(x:number)=>`${Math.floor(x*100)}%`;

function fraseSemCaptura(m:MetricasDoDia):string|null{
  if(m.janela)return null;
  if(m.registradoSegundos<=0)return null;
  const n=m.destinos.length;
  return `O agente não registrou atividade neste dia; há ${duracao(m.registradoSegundos)} registrados em ${n} ${n===1?'destino':'destinos'}.`;
}

function fraseConcentracao(m:MetricasDoDia):string|null{
  /* Destino com 0s (registro aprovado de zero hora) não recebeu tempo: não conta. */
  const comTempo=m.destinos.filter(d=>d.segundos>0);
  if(!m.janela||!comTempo.length)return null;
  const maior=comTempo[0],n=comTempo.length;
  const adj=faixa(FAIXAS_DE_ADJETIVO.participacao,maior.parte);
  const abertura=`Dia ${faixa(FAIXAS_DE_ADJETIVO.duracao,m.janela.segundos)} e ${adj}`;
  if(n===1)return `${abertura}: todo o tempo registrado foi para ${maior.nome}.`;
  return `${abertura}: ${n} destinos receberam tempo, e ${maior.nome} ficou com ${pct(maior.parte)} do registrado.`;
}

function fraseAproveitamento(m:MetricasDoDia):string|null{
  if(m.aproveitamento===null)return null;
  const det=duracao(m.detectadoSegundos),reg=duracao(m.registradoSegundos);
  if(m.registradoSegundos<=0)return `O agente detectou ${det}, e nada com destino foi registrado.`;
  if(m.registradoSegundos>m.detectadoSegundos)return `Foram registrados ${reg} com destino, mais que os ${det} detectados pelo agente.`;
  if(m.semDestinoSegundos<=0)return `Todo o tempo detectado (${det}) foi registrado com destino.`;
  return `Dos ${det} detectados, ${reg} foram registrados (${pct(m.aproveitamento)}); ${duracao(m.semDestinoSegundos)} ficaram sem destino.`;
}

function fraseFoco(m:MetricasDoDia):string|null{
  const f=m.foco;
  if(!f||f.segundos<=0)return null;
  const base=`Maior trecho dentro de um mesmo contexto: ${f.rotulo}, das ${hora(f.inicio)} às ${hora(f.fim)}, com ${duracao(f.segundos)} de atividade`;
  return f.totalNoDia>f.segundos?`${base}; no dia, ${f.rotulo} somou ${duracao(f.totalNoDia)}.`:`${base}.`;
}

function fraseDispersao(m:MetricasDoDia):string|null{
  if(!m.janela||m.foraDeAtividadeSegundos===null||m.foraDeAtividadeSegundos<=0)return null;
  return `Entre ${hora(m.janela.inicio)} e ${hora(m.janela.fim)}, ${duracao(m.foraDeAtividadeSegundos)} ficaram fora de atividade.`;
}

/* Ordem fixa: (sem captura), concentração, aproveitamento, foco, dispersão. */
const POSICOES:((m:MetricasDoDia)=>string|null)[]=[fraseSemCaptura,fraseConcentracao,fraseAproveitamento,fraseFoco,fraseDispersao];

export function resumoDoDia(m:MetricasDoDia):string[]{
  return POSICOES.map(f=>f(m)).filter((s):s is string=>s!==null);
}
