import {useState} from 'react';
import {useLocation} from 'react-router-dom';
import type {SupabaseClient} from '@supabase/supabase-js';
import {GuildHero} from './GuildHero';
import {ReviewSuggestions} from './ReviewSuggestions';
import {GapReview} from './GapReview';
import {PassiveReview} from './PassiveReview';
import PeriodSummary from './PeriodSummary';
import {DayReportContent} from './DayReportContent';
const localDay=()=>{const d=new Date();return [d.getFullYear(),String(d.getMonth()+1).padStart(2,'0'),String(d.getDate()).padStart(2,'0')].join('-')};
const shift=(day:string,amount:number)=>{const d=new Date(day+'T12:00:00');d.setDate(d.getDate()+amount);return [d.getFullYear(),String(d.getMonth()+1).padStart(2,'0'),String(d.getDate()).padStart(2,'0')].join('-')};
export function DayDashboard({db,userId,firstName,presentation='history'}:{db:SupabaseClient;userId:string;firstName:string;presentation?:'report'|'history'}){
 /* "Abrir meu dia" do Início manda o dia que estava na tela. */
 const pedido=(useLocation().state as {day?:unknown}|null)?.day;
 const [day,setDay]=useState(typeof pedido==='string'&&/^d{4}-d{2}-d{2}$/.test(pedido)&&pedido<=localDay()?pedido:localDay()),[refresh,setRefresh]=useState(0);
 const changed=()=>setRefresh(value=>value+1);
 if(presentation==='report')return <div className="day-report-page">
  <div className="day-switcher"><button aria-label="Dia anterior" onClick={()=>setDay(shift(day,-1))}>←</button><label>Dia do registro<input type="date" value={day} max={localDay()} onChange={e=>setDay(e.target.value)}/></label><button aria-label="Próximo dia" disabled={day>=localDay()} onClick={()=>setDay(shift(day,1))}>→</button>{day!==localDay()&&<button className="today-button" onClick={()=>setDay(localDay())}>Hoje</button>}</div>
  <DayReportContent db={db} userId={userId} day={day}/>
 </div>;
 return <><div className="day-switcher"><button aria-label="Dia anterior" onClick={()=>setDay(shift(day,-1))}>←</button><label>Dia do registro<input type="date" value={day} max={localDay()} onChange={e=>setDay(e.target.value)}/></label><button aria-label="Próximo dia" disabled={day>=localDay()} onClick={()=>setDay(shift(day,1))}>→</button>{day!==localDay()&&<button className="today-button" onClick={()=>setDay(localDay())}>Voltar para hoje</button>}</div><GuildHero db={db} userId={userId} firstName={firstName} day={day} refreshKey={refresh}/><GapReview db={db} userId={userId} day={day} onChanged={changed}/><PassiveReview day={day} onChanged={changed}/><ReviewSuggestions key={refresh} db={db} userId={userId} day={day} onChanged={changed}/><PeriodSummary db={db} userId={userId}/></>;
}
