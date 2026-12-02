import oficial from './assets/agente-oficial.webp';

/* Recorte do robô de frente da arte oficial com fundo transparente, feito
   uma vez no navegador (168×170 px, instantâneo) e guardado em memória.
   O fundo da arte é um azul-petróleo escuro — a mesma cor do visor e do
   corpo —, então remover pela cor apagaria o robô. Em vez disso:
   - uma silhueta medida linha a linha na arte (cabeça, corpo e mãos)
     define o que é robô: opaco, com borda suavizada;
   - fora dela só sobra o brilho ciano, translúcido; o resto fica transparente. */

const W=168,H=170;
/* Origem do robô de frente (Conectado) na arte oficial (1672×941). A versão
   cinza é o mesmo robô sem cor — como o "Sem conexão" da arte —, então sai
   deste recorte, com a forma idêntica. */
const ORIGEM=[924,596] as const;
const FUNDO=[6,18,23];

/* Contorno da cabeça: [y, x esquerdo, x direito], medido a cada 4 px. */
const CABECA:[number,number,number][]=[
 [8,87,98],[12,73,110],[16,61,122],[20,54,130],[24,48,136],[28,44,140],[32,38,144],
 [36,37,147],[40,34,149],[44,31,151],[48,30,153],[52,28,155],[56,27,156],[64,26,157],[76,28,155],
 [80,29,154],[84,32,153],[88,34,151],[92,38,148],[96,43,145],[100,49,141],[104,59,135],[107,70,120],
];
function naCabeca(x:number,y:number){
 for(let i=0;i<CABECA.length-1;i++){
  const [y0,l0,r0]=CABECA[i],[y1,l1,r1]=CABECA[i+1];
  if(y>=y0&&y<=y1){const t=(y-y0)/(y1-y0||1);return x>=l0+(l1-l0)*t&&x<=r0+(r1-r0)*t}
 }
 return false;
}
function elipse(x:number,y:number,cx:number,cy:number,rx:number,ry:number,ang=0){
 const c=Math.cos(ang),s=Math.sin(ang),dx=x-cx,dy=y-cy;
 const u=(dx*c+dy*s)/rx,v=(-dx*s+dy*c)/ry;return u*u+v*v;
}
function noRobo(x:number,y:number){
 if(naCabeca(x,y))return true;
 if(Math.hypot(x-88,y-127)<=34)return true;                       // corpo
 if(elipse(x,y,26,121,15.5,19,0.45)<=1)return true;               // mão esquerda
 return elipse(x,y,142,132,14,20,-0.35)<=1;                       // mão direita
 /* O anel não entra: é ciano e fica pela regra do brilho. */
}

type Variante='azul'|'cinza'|'laranja';
const LARANJA=[255,138,28];

function recorta(img:HTMLImageElement,[x0,y0]:readonly [number,number],variante:Variante){
 const c=document.createElement('canvas');c.width=W;c.height=H;
 const g=c.getContext('2d',{willReadFrequently:true})!;
 g.drawImage(img,x0,y0,W,H,0,0,W,H);
 const im=g.getImageData(0,0,W,H),d=im.data;
 /* Máscara com 4 amostras por pixel: borda suavizada (antisserrilhado). */
 const mask=new Float32Array(W*H);
 for(let y=0;y<H;y++)for(let x=0;x<W;x++){
  let n=0;for(const oy of [-.25,.25])for(const ox of [-.25,.25])if(noRobo(x+.5+ox,y+.5+oy))n++;
  mask[y*W+x]=n/4;
 }
 /* Faixa de borda (até 4 px para dentro): na arte, esses pixels já vêm
    misturados com o fundo escuro e, num tema claro, viram um contorno de
    "recortado". Ali o pixel só fica na medida em que se afasta da cor do
    fundo (cor para alfa); mais para dentro, a silhueta manda. */
 const R=4,borda=new Float32Array(W*H).fill(1);
 for(let y=0;y<H;y++)for(let x=0;x<W;x++){
  if(mask[y*W+x]<=0)continue;
  let dmin=R+1;
  for(let oy=-R;oy<=R;oy++)for(let ox=-R;ox<=R;ox++){
   const xx=x+ox,yy=y+oy;
   const fora=xx<0||yy<0||xx>=W||yy>=H||mask[yy*W+xx]<=0;
   if(fora){const dd=Math.hypot(ox,oy);if(dd<dmin)dmin=dd}
  }
  if(dmin<=R)borda[y*W+x]=dmin/R;
 }
 for(let y=0;y<H;y++)for(let x=0;x<W;x++){
  const k=(y*W+x)*4;
  let m=mask[y*W+x];
  const e=borda[y*W+x];
  if(m>0&&e<1){
   let ac=0;
   if(Math.hypot(x-88,y-127)<=34){
    /* Corpo (preto): fica o que se afasta da cor do fundo. */
    for(let ch=0;ch<3;ch++){const v=d[k+ch],b=FUNDO[ch],lim=v>b?255-b:b;if(lim>0)ac=Math.max(ac,Math.abs(v-b)/lim)}
    ac=Math.min(1,ac*1.8);
   }else{
    /* Cabeça e mãos (cromado): na borda, só os tons claros — o filete escuro
       e o ruído da compressão saem, e o contorno fica liso no tema claro. */
    const lum=0.3*d[k]+0.59*d[k+1]+0.11*d[k+2];
    ac=Math.max(0,Math.min(1,(lum-55)/70));
   }
   m*=e+(1-e)*ac;
   /* Contorno afinado ~1 px (onde a arte mistura o robô com o fundo) e
      transparência crescendo ao longo de ~2 px: sem corte seco de "recorte". */
   const dist=e*R,corpo=Math.hypot(x-88,y-127)<=34;
   m*=Math.max(0,Math.min(1,(dist-(corpo?0.8:1.4))/(corpo?2.2:2.4)));
  }
  /* Fora da silhueta: só o brilho ciano (verde+azul acima do vermelho). */
  const r=d[k],gg=d[k+1],b=d[k+2];
  let ciano=Math.max(0,Math.min(1,(((gg+b)/2-r)-24)/110))*Math.min(1,Math.max(gg,b)/180);
  /* Tema claro: o halo fraco da arte (ruído de compressão) parece sujeira
     sobre o branco; fica só a linha forte do anel e dos contornos. */
  if(variante==='laranja')ciano=Math.max(0,Math.min(1,(ciano-0.32)/0.38));
  const a=Math.max(m,ciano*(1-m));
  if(a<=0.02){d[k+3]=0;continue}
  if(m<1){
   /* Tira a cor do fundo misturada no brilho translúcido. */
   for(let ch=0;ch<3;ch++){
    const v=(d[k+ch]-FUNDO[ch]*(1-a))/a;
    d[k+ch]=Math.max(0,Math.min(255,Math.round(v)));
   }
  }
  if(variante==='cinza'){
   /* Sem cor, como o "Sem conexão" da arte: luminância, olhos e anel claros. */
   const l=Math.round(0.3*d[k]+0.59*d[k+1]+0.11*d[k+2]);
   d[k]=d[k+1]=d[k+2]=Math.min(255,Math.round(l*1.04));
  }else if(variante==='laranja'){
   /* Tema Branco: o robô "Pendências" da arte oficial — casco cromado e visor
      como estão; só o ciano (olhos, anel, contornos) vira laranja, com a
      mesma intensidade, e o cromado ganha um leve tom quente. */
   const r0=d[k],g0=d[k+1],b0=d[k+2];
   const l=0.3*r0+0.59*g0+0.11*b0;
   const cia=Math.max(0,Math.min(1,(((g0+b0)/2-r0)-20)/90));
   if(cia>0.05){
    const f=Math.min(1,Math.max(g0,b0)/235);
    for(let ch=0;ch<3;ch++)d[k+ch]=Math.round(d[k+ch]*(1-cia)+LARANJA[ch]*f*cia);
   }else if(l>120){
    d[k]=Math.min(255,r0+6);d[k+2]=Math.max(0,b0-6);
   }
  }
  d[k+3]=Math.round(a*255);
 }
 g.putImageData(im,0,0);
 return c.toDataURL('image/png');
}

export type Sprites={azul:string;cinza:string;laranja:string};
let pronto:Promise<Sprites>|null=null;

export function carregarSprites():Promise<Sprites>{
 if(!pronto)pronto=new Promise((ok,falha)=>{
  const img=new Image();
  img.onload=()=>{try{ok({azul:recorta(img,ORIGEM,'azul'),cinza:recorta(img,ORIGEM,'cinza'),laranja:recorta(img,ORIGEM,'laranja')})}catch(e){falha(e)}};
  img.onerror=falha;
  img.src=oficial;
 });
 return pronto;
}
