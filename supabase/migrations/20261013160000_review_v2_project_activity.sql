-- Review V2 capture without confirming the overlapping V1 daily aggregate.
-- Keep the capture's original project/scope immutable for stable replays.
alter table public.activity_capture_segments
  add column review_projeto_id uuid references public.projetos(id),
  add column review_title text;
alter table public.activity_capture_segments
  add constraint activity_segment_review_title_valid
  check (review_title is null or (length(btrim(review_title)) between 1 and 160));

create or replace function private.reconcile_activity_segments_for(p_profile uuid,p_device uuid,p_days date[]) returns void
language plpgsql security definer set search_path='' as $core$
declare
 timers tstzmultirange; b public.project_activity_buckets; entry_id uuid; cid uuid;
begin
 if (select role from public.profiles where id=p_profile and active) is null then raise exception 'Acesso inativo'; end if;
 perform pg_advisory_xact_lock(hashtextextended(p_profile::text,0));
 if coalesce(cardinality(p_days),0)=0 then return; end if;
 select coalesce(range_agg(tstzrange(a.hora_inicio,
   case when a.status='em_andamento' then null else a.hora_fim end,'[)')),'{}'::tstzmultirange)
 into timers from public.apontamentos a
 where a.profile_id=p_profile and a.modo='ponto' and a.capture_bucket_id is null
  and a.hora_inicio is not null
  and (a.status='em_andamento' or (a.status='finalizado' and a.hora_fim is not null))
  and exists(select 1 from unnest(p_days) d where tstzrange(a.hora_inicio,
   case when a.status='em_andamento' then null else a.hora_fim end,'[)') &&
   tstzrange(d::timestamp at time zone 'America/Sao_Paulo',(d+1)::timestamp at time zone 'America/Sao_Paulo','[)'));
 update public.activity_capture_segments s set
  accounted_intervals=s.raw_active_intervals-timers,
  accounted_seconds=coalesce((select sum(extract(epoch from(upper(r)-lower(r))))
   from unnest(s.raw_active_intervals-timers) r),0)
 where s.profile_id=p_profile and s.device_id=p_device
  and exists(select 1 from unnest(p_days) d where s.raw_interval &&
   tstzrange(d::timestamp at time zone 'America/Sao_Paulo',(d+1)::timestamp at time zone 'America/Sao_Paulo','[)'));

 update public.project_activity_buckets set accounted_seconds=0,updated_at=now()
 where profile_id=p_profile and device_id=p_device and day=any(p_days);
 with slices as (
  select s.*,d as day,tstzrange(d::timestamp at time zone 'America/Sao_Paulo',
    (d+1)::timestamp at time zone 'America/Sao_Paulo','[)') as day_range
  from public.activity_capture_segments s cross join unnest(p_days) d
  where s.profile_id=p_profile and s.device_id=p_device and s.raw_interval &&
    tstzrange(d::timestamp at time zone 'America/Sao_Paulo',(d+1)::timestamp at time zone 'America/Sao_Paulo','[)')
 ), totals as (
  select coalesce(review_projeto_id,projeto_id) as projeto_id,day,context_key,
   (array_agg(coalesce(review_title,context_label) order by evidence_captured_at desc,segment_id))[1] as label,
   sum(coalesce((select sum(extract(epoch from(upper(r)-lower(r))))
    from unnest(accounted_intervals*tstzmultirange(day_range)) r),0)) as seconds
  from slices group by coalesce(review_projeto_id,projeto_id),day,context_key
 )
 insert into public.project_activity_buckets(profile_id,device_id,day,projeto_id,context_key,review_label,accounted_seconds)
 select p_profile,p_device,day,projeto_id,context_key,label,seconds from totals
 on conflict(profile_id,device_id,day,projeto_id,context_key) do update set
  review_label=excluded.review_label,accounted_seconds=excluded.accounted_seconds,updated_at=now();

 for b in select * from public.project_activity_buckets
  where profile_id=p_profile and device_id=p_device and day=any(p_days) and projeto_id is not null order by id
 loop
  if b.apontamento_id is null and b.accounted_seconds=0 then continue; end if;
  entry_id:=coalesce(b.apontamento_id,gen_random_uuid());
  update public.project_activity_buckets set apontamento_id=entry_id where id=b.id;
  insert into private.activity_bucket_sync_context(transaction_id,profile_id,bucket_id,apontamento_id)
   values(txid_current(),p_profile,b.id,entry_id);
  if b.apontamento_id is null then
   select cliente_id into cid from public.projetos where id=b.projeto_id and created_by=p_profile;
   if not found then raise exception 'Projeto sem acesso'; end if;
   insert into public.apontamentos(id,profile_id,cliente_id,projeto_id,data,descricao,horas_gastas,
    modo,status,approval_status,tipo,capture_bucket_id)
   values(entry_id,p_profile,cid,b.projeto_id,b.day,b.review_label,b.accounted_seconds/3600,
    'manual','finalizado','aprovado','projeto',b.id);
  else
   if not exists(select 1 from public.apontamentos where id=entry_id and profile_id=p_profile
    and capture_bucket_id=b.id and projeto_id=b.projeto_id and data=b.day and modo='manual'
    and status='finalizado' and approval_status='aprovado') then raise exception 'Identidade do apontamento diverge do bucket'; end if;
   if exists(select 1 from public.apontamentos where id=entry_id
    and abs(horas_gastas-b.accounted_seconds/3600)<0.00000001 and descricao=b.review_label) then
    delete from private.activity_bucket_sync_context where transaction_id=txid_current() and bucket_id=b.id;
    continue;
   end if;
   update public.apontamentos set horas_gastas=b.accounted_seconds/3600,descricao=b.review_label
   where id=entry_id and profile_id=p_profile and capture_bucket_id=b.id;
   if not found then raise exception 'Apontamento oficial do bucket não encontrado'; end if;
  end if;
  delete from private.activity_bucket_sync_context where transaction_id=txid_current() and bucket_id=b.id;
 end loop;
end $core$;

create function private.confirm_v2_project_activity(p_bucket_id uuid,p_projeto_id uuid,p_title text) returns uuid
language plpgsql security definer set search_path='' as $core$
declare
 uid uuid:=auth.uid(); b public.project_activity_buckets; clean_title text:=nullif(btrim(p_title),'');
 entry_id uuid; segment_count integer;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_bucket_id is null or p_projeto_id is null or clean_title is null or length(clean_title)>160 then
  raise exception 'Dados de registro inválidos'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 select * into b from public.project_activity_buckets where id=p_bucket_id and profile_id=uid for update;
 if not found or b.projeto_id is not null or b.accounted_seconds<=0 then
  raise exception 'Atividade sem tempo pendente'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text||'/'||b.device_id::text,1));
 if not exists(select 1 from public.projetos where id=p_projeto_id and created_by=uid
   and status='em_andamento' and archived_at is null) then raise exception 'Projeto indisponível'; end if;
 -- A cross-midnight segment requires a per-day allocation; never move time from another day.
 if exists(select 1 from public.activity_capture_segments s where s.profile_id=uid and s.device_id=b.device_id
   and s.projeto_id is null and s.review_projeto_id is null and s.context_key=b.context_key
   and s.raw_interval && tstzrange(b.day::timestamp at time zone 'America/Sao_Paulo',
      (b.day+1)::timestamp at time zone 'America/Sao_Paulo','[)')
   and (s.raw_start_at < b.day::timestamp at time zone 'America/Sao_Paulo'
     or s.raw_end_at > (b.day+1)::timestamp at time zone 'America/Sao_Paulo')) then
  raise exception 'Há captura atravessando a meia-noite; divida esse intervalo antes de registrar'; end if;
 update public.activity_capture_segments s set review_projeto_id=p_projeto_id,review_title=clean_title
 where s.profile_id=uid and s.device_id=b.device_id and s.projeto_id is null
  and s.review_projeto_id is null and s.context_key=b.context_key
  and s.raw_interval && tstzrange(b.day::timestamp at time zone 'America/Sao_Paulo',
    (b.day+1)::timestamp at time zone 'America/Sao_Paulo','[)');
 get diagnostics segment_count=row_count;
 if segment_count=0 then raise exception 'Segmentos da atividade não encontrados'; end if;
 perform private.reconcile_activity_segments_for(uid,b.device_id,array[b.day]);
 select apontamento_id into entry_id from public.project_activity_buckets
 where profile_id=uid and device_id=b.device_id and day=b.day and projeto_id=p_projeto_id
  and context_key=b.context_key;
 if entry_id is null then raise exception 'Não foi possível criar o apontamento'; end if;
 return entry_id;
end $core$;
revoke all on function private.confirm_v2_project_activity(uuid,uuid,text) from public,anon,authenticated;
create function public.confirm_v2_project_activity(p_bucket_id uuid,p_projeto_id uuid,p_title text) returns uuid
language sql security invoker set search_path='' as $core$
 select private.confirm_v2_project_activity(p_bucket_id,p_projeto_id,p_title)
$core$;
revoke all on function public.confirm_v2_project_activity(uuid,uuid,text) from public,anon;
grant execute on function public.confirm_v2_project_activity(uuid,uuid,text) to authenticated;
