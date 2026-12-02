import {useEffect,useRef} from 'react';
import type {ColorTheme} from './colorTheme';

/** One canvas for ambient motion; no React updates on animation frames. */
export function GridEffects({paused=false,theme='blue'}:{paused?:boolean;theme?:ColorTheme}) {
  const ref=useRef<HTMLCanvasElement>(null);
  useEffect(()=>{
    const canvas=ref.current,ctx=canvas?.getContext('2d');
    if(!canvas||!ctx)return;
    const motion=matchMedia('(prefers-reduced-motion: reduce)');
    const lowPower=(navigator.hardwareConcurrency||4)<=2;
    let frame=0,width=0,height=0,last=-Infinity,elapsed=0,previous=0;
    const particles=Array.from({length:lowPower?45:110},(_,i)=>({x:((i*7919)%997)/997,y:((i*3571)%991)/991,size:i%9===0?2:1,speed:2+i%5}));
    const staticMode=()=>paused||motion.matches;
    // Ler tokens de cor do documento. Em fundo claro o alfa precisa ser maior
    // para as partículas ficarem visíveis; tema branco multiplica por 2.6.
    const styles=getComputedStyle(document.documentElement);
    const accent=styles.getPropertyValue('--hc-accent').trim()||'#09bcbc';
    const spark=styles.getPropertyValue('--hc-accent-hot').trim()||'#06e1e3';
    const weight=theme==='white'?2.6:1;
    const tint=(alpha:number)=>`color-mix(in srgb, ${accent} ${Math.min(alpha*weight*100,100)}%, transparent)`;
    const spark_tint=(alpha:number)=>`color-mix(in srgb, ${spark} ${Math.min(alpha*weight*100,100)}%, transparent)`;
    function paint(time:number){
      ctx!.clearRect(0,0,width,height);
      for(let lane=0;lane<6;lane++){
        const x=width*(.075+lane*.17),offset=lane*73;
        ctx!.strokeStyle=tint(.045);ctx!.lineWidth=1;
        ctx!.beginPath();ctx!.moveTo(x,0);ctx!.lineTo(x,height);ctx!.stroke();
        const y=((time*(15+lane*2)+offset)%(height+200))-100;
        const trail=ctx!.createLinearGradient(0,y-95,0,y);
        trail.addColorStop(0,tint(0));trail.addColorStop(1,tint(.32));
        ctx!.fillStyle=trail;ctx!.fillRect(x,y-95,1,95);
        ctx!.fillStyle=spark_tint(.6);ctx!.fillRect(x-.5,y,2,3);
        const arm=lane%2===0?1:-1;
        ctx!.strokeStyle=tint(.09);ctx!.beginPath();ctx!.moveTo(x,y-65);ctx!.lineTo(x+arm*20,y-65);ctx!.lineTo(x+arm*20,y-110);ctx!.stroke();
      }
      particles.forEach((p,i)=>{
        const x=(p.x*width+Math.sin(time*.12+i)*10+width)%width;
        const y=(p.y*height+time*p.speed)%(height+8)-4;
        const alpha=.12+(i%5)*.06+(Math.sin(time*.65+i)+1)*.07;
        ctx!.fillStyle=tint(alpha);ctx!.fillRect(x,y,p.size,p.size);
        if(i%11===0){ctx!.fillStyle=tint(alpha*.45);ctx!.fillRect(x-3,y,7,1);ctx!.fillRect(x,y-3,1,7);}
        if(i%7===0){ctx!.fillStyle=tint(.1);ctx!.fillRect(x,y-11,1,9);}
      });
      for(let i=0;i<5;i++){
        const x=((time*(11+i*3)+i*width*.21)%(width+100))-100,y=height*(.16+i*.18);
        const glow=ctx!.createLinearGradient(x,0,x+72,0);
        glow.addColorStop(0,tint(0));glow.addColorStop(1,tint(.18));
        ctx!.fillStyle=glow;ctx!.fillRect(x,y,72,1);
      }
    }
    function draw(now:number){
      if(document.hidden||staticMode())return;
      if(previous)elapsed+=Math.min(now-previous,100);previous=now;
      if(now-last>=(lowPower?66:33)){paint(elapsed/1000);last=now;}
      frame=requestAnimationFrame(draw);
    }
    function resize(){width=innerWidth;height=innerHeight;const ratio=Math.min(devicePixelRatio||1,1.5);canvas!.width=width*ratio;canvas!.height=height*ratio;ctx!.setTransform(ratio,0,0,ratio,0,0);paint(elapsed/1000);}
    function restart(){cancelAnimationFrame(frame);previous=0;last=-Infinity;paint(elapsed/1000);if(!document.hidden&&!staticMode())frame=requestAnimationFrame(draw);}
    resize();restart();addEventListener('resize',resize);document.addEventListener('visibilitychange',restart);motion.addEventListener('change',restart);
    return()=>{cancelAnimationFrame(frame);removeEventListener('resize',resize);document.removeEventListener('visibilitychange',restart);motion.removeEventListener('change',restart)};
  },[paused,theme]);
  return <><div className="grid-atmosphere" aria-hidden="true"/><canvas className="grid-particles" ref={ref} aria-hidden="true"/><div className="grid-texture" aria-hidden="true"/><div className="grid-scanner" aria-hidden="true"><div className="grid-scanner-beam"/></div></>;
}

export function useReveals(key:string) {
  useEffect(()=>{
    const observer=new IntersectionObserver(entries=>{for(const entry of entries)if(entry.isIntersecting){entry.target.classList.add('revealed');observer.unobserve(entry.target)}},{threshold:.08});
    document.querySelectorAll('[data-reveal]').forEach(el=>observer.observe(el));
    return()=>observer.disconnect();
  },[key]);
}
