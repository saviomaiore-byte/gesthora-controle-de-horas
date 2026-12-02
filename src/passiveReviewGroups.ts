import type {PassiveOverlap} from './extension';

export type PassiveOverlapGroup = {
 key:string;
 ids:number[];
 started_at:string;
 ended_at:string;
 seconds:number;
 media_title:string;
 media_kind:PassiveOverlap['media_kind'];
 media_session?:string;
 foregrounds:string[];
};

const LEGACY_JOIN_GAP_MS=5*60*1000;
export const MIN_REVIEW_SECONDS=300;
export const isReviewableOverlapGroup=(group:PassiveOverlapGroup)=>group.seconds>=MIN_REVIEW_SECONDS;

export function groupPassiveOverlaps(periods:PassiveOverlap[]):PassiveOverlapGroup[] {
 const ordered=[...periods].sort((a,b)=>Date.parse(a.started_at)-Date.parse(b.started_at)||a.id-b.id);
 const groups:PassiveOverlapGroup[]=[];
 for(const period of ordered){
  const last=groups.at(-1);
  const contiguous=last&&(
   period.media_session
    ? period.media_session===last.media_session
    : !last.media_session&&period.media_kind===last.media_kind&&
      period.media_title===last.media_title&&
      Date.parse(period.started_at)-Date.parse(last.ended_at)<=LEGACY_JOIN_GAP_MS);
  if(contiguous){
   last.ids.push(period.id);
   last.seconds+=Math.max(0,period.seconds);
   if(Date.parse(period.ended_at)>Date.parse(last.ended_at))last.ended_at=period.ended_at;
   if(period.foreground&&!last.foregrounds.includes(period.foreground))last.foregrounds.push(period.foreground);
  }else groups.push({
   key:String(period.id),ids:[period.id],started_at:period.started_at,ended_at:period.ended_at,
   seconds:Math.max(0,period.seconds),media_title:period.media_title,media_kind:period.media_kind,
   media_session:period.media_session,
   foregrounds:period.foreground?[period.foreground]:[]
  });
 }
 return groups;
}
