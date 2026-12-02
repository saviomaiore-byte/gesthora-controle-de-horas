import {useEffect,useRef} from 'react';
import type {ReactNode} from 'react';
import {extensionVersion,type Connection} from './extension';

/** Header and ticker share one sticky surface, including the two-row mobile header. */
export function GridChrome({children,connection,signedIn,paused,onToggleMotion}:{children:ReactNode;connection:Connection|null;signedIn:boolean;paused:boolean;onToggleMotion:()=>void}){
  const ref=useRef<HTMLDivElement>(null),group=useRef<HTMLDivElement>(null);
  useEffect(()=>{
    const node=ref.current;
    if(!node)return;
    const measure=()=>{
      document.documentElement.style.setProperty('--grid-chrome-height',`${node.offsetHeight}px`);
      document.documentElement.style.setProperty('--grid-viewport-width',`${document.documentElement.clientWidth}px`);
      if(group.current)node.style.setProperty('--ticker-duration',`${group.current.scrollWidth/36}s`);
    };
    const observer=new ResizeObserver(measure);observer.observe(node);if(group.current)observer.observe(group.current);
    measure();document.fonts.ready.then(measure);addEventListener('resize',measure);
    return()=>{observer.disconnect();removeEventListener('resize',measure)};
  },[]);
  const items=[
    ['GestHora',`V ${extensionVersion}`],
    ['AGENTE',connection===null?'VERIFICANDO':connection.ok?'CONECTADO':'DESCONECTADO'],
    ['CONTA',signedIn?'AUTENTICADA':'AGUARDANDO LOGIN'],
    ['FILA',`${connection===null?'—':connection.pending} EVENTOS`],
    ['FLUXO','CAPTURAR · REVISAR · REGISTRAR'],
    ['SEU TEMPO','EM UM SÓ LUGAR.'],
  ];
  return <div className="grid-chrome" ref={ref}>{children}<div className="grid-ticker" role="region" aria-label="Resumo do sistema">
    <div className="grid-ticker-viewport"><div className="grid-ticker-track">{[0,1].map(copy=><div className="grid-ticker-group" key={copy} ref={copy===0?group:undefined} aria-hidden={copy===1?true:undefined}>{items.map(([label,value])=><span className="grid-ticker-item" key={label}><i aria-hidden="true"/>{label}: <b>{value}</b></span>)}</div>)}</div></div>
    <button className="grid-motion-toggle" onClick={onToggleMotion} aria-label={paused?'Retomar animações':'Pausar animações'} title={paused?'Retomar animações':'Pausar animações'}><span aria-hidden="true">{paused?'▷':'Ⅱ'}</span></button>
  </div></div>;
}
