begin;

-- A captura V2 (automática, por bucket) tinha duas rigidezes que a V1 não tem
-- mais (20261016170000): exigia exatamente um destino (projeto, cliente OU
-- empresa) e nunca gravava hora_inicio/hora_fim no apontamento final — o tempo
-- vivia só nos segmentos capturados. Esta migração alinha os dois fluxos:
-- qualquer combinação de projeto/cliente/empresa passa a ser aceita, e o
-- horário real (do primeiro ao último instante efetivamente contabilizado)
-- passa a ser gravado no registro.

-- ── Schema ────────────────────────────────────────────────────────────────
-- Um segmento podia ter no máximo um destino de revisão; agora pode ter os
-- três, então a trava de exclusividade sai.
alter table public.activity_capture_segments drop constraint activity_segment_review_destino_unico;

-- O bucket passa a carregar o horário calculado na reconciliação, pra não
-- precisar recalcular do zero toda vez que o apontamento for lido/atualizado.
alter table public.project_activity_buckets
 add column review_start_at timestamptz,
 add column review_end_at timestamptz;

-- ── reconcile_activity_segments_for ─────────────────────────────────────────
-- Calcula o início/fim de cada grupo (min/max dos intervalos realmente
-- contabilizados, já descontados cronômetro e pausas) e carrega isso pro
-- bucket e pro apontamento. Os dois branches de criação (projeto / sem
-- projeto) deixam de exigir exatamente um destino: projeto, cliente e
-- empresa viram campos independentes, como já é no registro manual.
create or replace function private.reconcile_activity_segments_for(p_profile uuid, p_device uuid, p_days date[])
 returns void
 language plpgsql
 security definer
 set search_path to ''
as $function$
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
 -- Pausas do agente contam como cronômetro: o tempo nelas não é contabilizado.
 timers:=timers+coalesce((select range_agg(tstzrange(cp.started_at,cp.ended_at,'[)'))
  from public.capture_pauses cp
  where cp.profile_id=p_profile
   and exists(select 1 from unnest(p_days) d where tstzrange(cp.started_at,cp.ended_at,'[)') &&
    tstzrange(d::timestamp at time zone 'America/Sao_Paulo',(d+1)::timestamp at time zone 'America/Sao_Paulo','[)'))),
  '{}'::tstzmultirange);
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
    (d+1)::timestamp at time zone 'America/Sao_Paulo','[)') as day_range,
   (select min(lower(r)) from unnest(s.accounted_intervals*tstzmultirange(tstzrange(
     d::timestamp at time zone 'America/Sao_Paulo',(d+1)::timestamp at time zone 'America/Sao_Paulo','[)'))) r) as slice_start,
   (select max(upper(r)) from unnest(s.accounted_intervals*tstzmultirange(tstzrange(
     d::timestamp at time zone 'America/Sao_Paulo',(d+1)::timestamp at time zone 'America/Sao_Paulo','[)'))) r) as slice_end
  from public.activity_capture_segments s cross join unnest(p_days) d
  where s.profile_id=p_profile and s.device_id=p_device and s.raw_interval &&
    tstzrange(d::timestamp at time zone 'America/Sao_Paulo',(d+1)::timestamp at time zone 'America/Sao_Paulo','[)')
 ), totals as (
  select coalesce(review_projeto_id,projeto_id) as projeto_id,review_cliente_id,review_empresa_id,day,context_key,
   (array_agg(coalesce(review_title,context_label) order by evidence_captured_at desc,segment_id))[1] as label,
   sum(coalesce((select sum(extract(epoch from(upper(r)-lower(r))))
    from unnest(accounted_intervals*tstzmultirange(day_range)) r),0)) as seconds,
   min(slice_start) as start_at, max(slice_end) as end_at
  from slices group by coalesce(review_projeto_id,projeto_id),review_cliente_id,review_empresa_id,day,context_key
 )
 insert into public.project_activity_buckets(profile_id,device_id,day,projeto_id,review_cliente_id,review_empresa_id,
  context_key,review_label,accounted_seconds,review_start_at,review_end_at)
 select p_profile,p_device,day,projeto_id,review_cliente_id,review_empresa_id,context_key,label,seconds,start_at,end_at from totals
 -- cliente_id remains NULL here, matching the existing V2 bucket model; the
 -- unique index uses NULLS NOT DISTINCT and therefore safely upserts this slot.
 on conflict(profile_id,device_id,day,projeto_id,cliente_id,review_cliente_id,review_empresa_id,context_key) do update set
  review_label=excluded.review_label,accounted_seconds=excluded.accounted_seconds,
  review_start_at=excluded.review_start_at,review_end_at=excluded.review_end_at,updated_at=now();

 for b in select * from public.project_activity_buckets
  where profile_id=p_profile and device_id=p_device and day=any(p_days) and (projeto_id is not null or review_cliente_id is not null or review_empresa_id is not null or apontamento_id is not null) order by id
 loop
  if b.apontamento_id is null and b.accounted_seconds=0 then continue; end if;
  if b.apontamento_id is not null and exists(select 1 from private.record_edits re where re.entry_id=b.apontamento_id) then
   perform private.sync_edited_record(b.apontamento_id);
   continue;
  end if;
  entry_id:=coalesce(b.apontamento_id,gen_random_uuid());
  update public.project_activity_buckets set apontamento_id=entry_id where id=b.id;
  insert into private.activity_bucket_sync_context(transaction_id,profile_id,bucket_id,apontamento_id)
   values(txid_current(),p_profile,b.id,entry_id);
  if b.apontamento_id is null then
   if b.projeto_id is not null then
    select cliente_id into cid from public.projetos where id=b.projeto_id and created_by=p_profile;
    if not found then raise exception 'Projeto sem acesso'; end if;
    insert into public.apontamentos(id,profile_id,cliente_id,empresa_id,projeto_id,data,hora_inicio,hora_fim,descricao,horas_gastas,
     modo,status,approval_status,tipo,capture_bucket_id)
    values(entry_id,p_profile,coalesce(b.review_cliente_id,cid),b.review_empresa_id,b.projeto_id,b.day,
     b.review_start_at,b.review_end_at,b.review_label,b.accounted_seconds/3600,
     'manual','finalizado','aprovado','projeto',b.id);
   else
    insert into public.apontamentos(id,profile_id,cliente_id,empresa_id,projeto_id,data,hora_inicio,hora_fim,descricao,horas_gastas,
     modo,status,approval_status,tipo,capture_bucket_id)
    values(entry_id,p_profile,b.review_cliente_id,b.review_empresa_id,null,b.day,
     b.review_start_at,b.review_end_at,b.review_label,b.accounted_seconds/3600,
     'manual','finalizado','aprovado',case when b.review_cliente_id is not null then 'projeto' else 'interno' end,b.id);
   end if;
  else
   if not exists(select 1 from public.apontamentos where id=entry_id and profile_id=p_profile
    and capture_bucket_id=b.id and projeto_id is not distinct from b.projeto_id and data=b.day and modo='manual'
    and status='finalizado' and approval_status='aprovado') then raise exception 'Identidade do apontamento diverge do bucket'; end if;
   if exists(select 1 from public.apontamentos where id=entry_id
    and abs(horas_gastas-b.accounted_seconds/3600)<0.00000001 and descricao=b.review_label
    and hora_inicio is not distinct from b.review_start_at and hora_fim is not distinct from b.review_end_at) then
    delete from private.activity_bucket_sync_context where transaction_id=txid_current() and bucket_id=b.id;
    continue;
   end if;
   update public.apontamentos set horas_gastas=b.accounted_seconds/3600,descricao=b.review_label,
    hora_inicio=b.review_start_at,hora_fim=b.review_end_at
   where id=entry_id and profile_id=p_profile and capture_bucket_id=b.id;
   if not found then raise exception 'Apontamento oficial do bucket não encontrado'; end if;
  end if;
  delete from private.activity_bucket_sync_context where transaction_id=txid_current() and bucket_id=b.id;
 end loop;
end $function$;

-- ── confirm_v2_project_activity: ao menos um destino, não exatamente um ────
create or replace function private.confirm_v2_project_activity(
 p_bucket_id uuid,p_projeto_id uuid,p_title text,p_cliente_id uuid default null,p_empresa_id uuid default null
) returns uuid
language plpgsql security definer set search_path='' as $$
declare
 uid uuid:=auth.uid(); b public.project_activity_buckets; clean_title text:=nullif(btrim(p_title),'');
 entry_id uuid; segment_count integer;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_bucket_id is null or clean_title is null or length(clean_title)>160 then
  raise exception 'Dados de registro inválidos'; end if;
 if p_projeto_id is null and p_cliente_id is null and p_empresa_id is null then
  raise exception 'Escolha ao menos um destino: projeto, cliente ou empresa'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 select * into b from public.project_activity_buckets where id=p_bucket_id and profile_id=uid for update;
 if not found or b.projeto_id is not null or b.review_cliente_id is not null or b.review_empresa_id is not null
    or b.accounted_seconds<=0 then
  raise exception 'Atividade sem tempo pendente'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text||'/'||b.device_id::text,1));
 if p_projeto_id is not null and not private.can_read_project(p_projeto_id) then raise exception 'Projeto sem acesso'; end if;
 if p_cliente_id is not null and not private.can_read_client(p_cliente_id) then raise exception 'Cliente sem acesso'; end if;
 if p_empresa_id is not null and not private.can_read_empresa(p_empresa_id) then raise exception 'Empresa sem acesso'; end if;
 -- Segmento atravessando a meia-noite exige alocação por dia; nunca mover
 -- tempo de outro dia.
 if exists(select 1 from public.activity_capture_segments s where s.profile_id=uid and s.device_id=b.device_id
   and s.projeto_id is null and s.review_projeto_id is null and s.review_cliente_id is null and s.review_empresa_id is null
   and s.context_key=b.context_key
   and s.raw_interval && tstzrange(b.day::timestamp at time zone 'America/Sao_Paulo',
      (b.day+1)::timestamp at time zone 'America/Sao_Paulo','[)')
   and (s.raw_start_at < b.day::timestamp at time zone 'America/Sao_Paulo'
     or s.raw_end_at > (b.day+1)::timestamp at time zone 'America/Sao_Paulo')) then
  raise exception 'Há captura atravessando a meia-noite; divida esse intervalo antes de registrar'; end if;
 update public.activity_capture_segments s set
  review_projeto_id=p_projeto_id,review_cliente_id=p_cliente_id,review_empresa_id=p_empresa_id,review_title=clean_title
 where s.profile_id=uid and s.device_id=b.device_id and s.projeto_id is null
  and s.review_projeto_id is null and s.review_cliente_id is null and s.review_empresa_id is null
  and s.context_key=b.context_key
  and s.raw_interval && tstzrange(b.day::timestamp at time zone 'America/Sao_Paulo',
    (b.day+1)::timestamp at time zone 'America/Sao_Paulo','[)');
 get diagnostics segment_count=row_count;
 if segment_count=0 then raise exception 'Segmentos da atividade não encontrados'; end if;
 perform private.reconcile_activity_segments_for(uid,b.device_id,array[b.day]);
 select apontamento_id into entry_id from public.project_activity_buckets
 where profile_id=uid and device_id=b.device_id and day=b.day and context_key=b.context_key
  and projeto_id is not distinct from p_projeto_id
  and review_cliente_id is not distinct from p_cliente_id
  and review_empresa_id is not distinct from p_empresa_id;
 if entry_id is null then raise exception 'Não foi possível criar o apontamento'; end if;
 return entry_id;
end $$;

-- ── split_v2_pending_activity: mesma relaxação de destino ──────────────────
create or replace function private.split_v2_pending_activity(
 p_bucket_id uuid,p_seconds numeric,p_title text,
 p_projeto_id uuid default null,p_cliente_id uuid default null,p_empresa_id uuid default null
) returns uuid
language plpgsql security definer set search_path='' as $$
declare
 uid uuid:=auth.uid(); b public.project_activity_buckets; clean_title text:=nullif(btrim(p_title),'');
 entry_id uuid;
 seg record; remaining numeric; taken_ranges tstzmultirange; remainder_ranges tstzmultirange;
 iv tstzrange; iv_seconds numeric; cut timestamptz; taken_seconds numeric;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_bucket_id is null or clean_title is null or length(clean_title)>160
  or p_seconds is null or p_seconds<=0 or p_seconds>='Infinity'::numeric then
  raise exception 'Dados da divisão inválidos'; end if;
 if p_projeto_id is null and p_cliente_id is null and p_empresa_id is null then
  raise exception 'Escolha ao menos um destino: projeto, cliente ou empresa'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 select * into b from public.project_activity_buckets where id=p_bucket_id and profile_id=uid for update;
 if not found or b.projeto_id is not null or b.review_cliente_id is not null or b.review_empresa_id is not null
    or b.accounted_seconds<=0 then raise exception 'Atividade sem tempo pendente'; end if;
 if p_seconds>b.accounted_seconds then raise exception 'A divisão não pode ultrapassar o tempo pendente disponível'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text||'/'||b.device_id::text,1));
 if p_projeto_id is not null and not private.can_read_project(p_projeto_id) then raise exception 'Projeto sem acesso'; end if;
 if p_cliente_id is not null and not private.can_read_client(p_cliente_id) then raise exception 'Cliente sem acesso'; end if;
 if p_empresa_id is not null and not private.can_read_empresa(p_empresa_id) then raise exception 'Empresa sem acesso'; end if;
 if exists(select 1 from public.activity_capture_segments s where s.profile_id=uid and s.device_id=b.device_id
   and s.projeto_id is null and s.review_projeto_id is null and s.review_cliente_id is null and s.review_empresa_id is null
   and s.context_key=b.context_key
   and s.raw_interval && tstzrange(b.day::timestamp at time zone 'America/Sao_Paulo',
      (b.day+1)::timestamp at time zone 'America/Sao_Paulo','[)')
   and (s.raw_start_at < b.day::timestamp at time zone 'America/Sao_Paulo'
     or s.raw_end_at > (b.day+1)::timestamp at time zone 'America/Sao_Paulo')) then
  raise exception 'Há captura atravessando a meia-noite; divida esse intervalo antes de registrar'; end if;

 remaining:=p_seconds;
 for seg in select * from public.activity_capture_segments
  where profile_id=uid and device_id=b.device_id and projeto_id is null
   and review_projeto_id is null and review_cliente_id is null and review_empresa_id is null
   and context_key=b.context_key
   and raw_interval && tstzrange(b.day::timestamp at time zone 'America/Sao_Paulo',
     (b.day+1)::timestamp at time zone 'America/Sao_Paulo','[)')
  order by raw_start_at,segment_id for update
 loop
  exit when remaining<=0;
  if seg.accounted_seconds<=remaining+0.000001 then
   -- Cabe o segmento inteiro dentro do que falta separar.
   update public.activity_capture_segments set review_projeto_id=p_projeto_id,
    review_cliente_id=p_cliente_id,review_empresa_id=p_empresa_id,review_title=clean_title
   where profile_id=uid and device_id=b.device_id and segment_id=seg.segment_id;
   remaining:=remaining-seg.accounted_seconds;
  else
   -- Recorta só os primeiros `remaining` segundos deste segmento, em ordem
   -- cronológica dos pedaços ativos (accounted_intervals já exclui o que os
   -- cronômetros e as pausas tomaram).
   taken_ranges:='{}'::tstzmultirange;
   for iv in select unnest(seg.accounted_intervals) loop
    exit when remaining<=0;
    iv_seconds:=extract(epoch from(upper(iv)-lower(iv)));
    if iv_seconds<=remaining then
     taken_ranges:=taken_ranges+tstzmultirange(iv);
     remaining:=remaining-iv_seconds;
    else
     cut:=lower(iv)+make_interval(secs=>remaining);
     taken_ranges:=taken_ranges+tstzmultirange(tstzrange(lower(iv),cut,'[)'));
     remaining:=0;
    end if;
   end loop;
   remainder_ranges:=seg.accounted_intervals-taken_ranges;
   taken_seconds:=coalesce((select sum(extract(epoch from(upper(r)-lower(r)))) from unnest(taken_ranges) r),0);
   insert into public.activity_capture_segments(
    profile_id,device_id,segment_id,raw_start_at,raw_end_at,raw_active_seconds,raw_active_intervals,
    accounted_intervals,accounted_seconds,context_key,context_label,evidence_captured_at,received_at,
    review_projeto_id,review_cliente_id,review_empresa_id,review_title)
   values(uid,b.device_id,gen_random_uuid(),seg.raw_start_at,seg.raw_end_at,taken_seconds,taken_ranges,
    taken_ranges,taken_seconds,seg.context_key,seg.context_label,seg.evidence_captured_at,now(),
    p_projeto_id,p_cliente_id,p_empresa_id,clean_title);
   -- reconcile_activity_segments_for recalcula accounted_intervals a partir de
   -- raw_active_intervals em toda chamada; sem encolher raw_active_intervals e
   -- raw_active_seconds aqui também, a reconciliação desfaria o corte e
   -- devolveria o pedaço separado de volta pro segmento original.
   update public.activity_capture_segments set
    raw_active_intervals=remainder_ranges,
    raw_active_seconds=raw_active_seconds-taken_seconds,
    accounted_intervals=remainder_ranges,
    accounted_seconds=coalesce((select sum(extract(epoch from(upper(r)-lower(r)))) from unnest(remainder_ranges) r),0)
   where profile_id=uid and device_id=b.device_id and segment_id=seg.segment_id;
  end if;
 end loop;
 if remaining>0.000001 then raise exception 'Não foi possível separar o tempo solicitado'; end if;
 perform private.reconcile_activity_segments_for(uid,b.device_id,array[b.day]);
 select apontamento_id into entry_id from public.project_activity_buckets
 where profile_id=uid and device_id=b.device_id and day=b.day and context_key=b.context_key
  and projeto_id is not distinct from p_projeto_id
  and review_cliente_id is not distinct from p_cliente_id
  and review_empresa_id is not distinct from p_empresa_id;
 if entry_id is null then raise exception 'Não foi possível criar o apontamento'; end if;
 return entry_id;
end $$;

-- ── split_confirmed_daily_activity: mesma relaxação (aqui "nenhum" dos três
-- continua válido — é a divisão de um registro já confirmado pra um novo
-- registro interno, igual já era o caso antes desta migração) ──────────────
create or replace function private.split_confirmed_daily_activity(
 p_day date,p_context_key text,p_request_id uuid,p_title text,p_detail text,p_seconds numeric,
 p_projeto_id uuid,p_cliente_id uuid,p_empresa_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $function$
declare
 uid uuid:=auth.uid(); daily public.activity_daily; original public.apontamentos;
 existing public.activity_capture_splits; record_tipo text;
 child_id uuid:=gen_random_uuid(); before_seconds numeric; remaining_seconds numeric;
 remaining_confirmed numeric; clean_title text:=nullif(btrim(p_title),''); clean_detail text:=nullif(btrim(p_detail),'');
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_day is null or nullif(btrim(p_context_key),'') is null or length(p_context_key)>180
  or p_request_id is null or clean_title is null or length(clean_title)>160
  or length(coalesce(clean_detail,''))>2000 or p_seconds is null or p_seconds<=0
  or p_seconds>='Infinity'::numeric then raise exception 'Dados da divisão inválidos'; end if;
 if p_projeto_id is not null and not private.can_read_project(p_projeto_id) then raise exception 'Projeto sem acesso'; end if;
 if p_cliente_id is not null and not private.can_read_client(p_cliente_id) then raise exception 'Cliente sem acesso'; end if;
 if p_empresa_id is not null and not private.can_read_empresa(p_empresa_id) then raise exception 'Empresa sem acesso'; end if;
 record_tipo:=case when p_projeto_id is not null or p_cliente_id is not null then 'projeto' else 'interno' end;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 select * into existing from public.activity_capture_splits where profile_id=uid and request_id=p_request_id for update;
 if found then
  if existing.day<>p_day or existing.context_key<>p_context_key or existing.title<>clean_title
   or existing.detail is distinct from clean_detail or existing.seconds<>p_seconds
   or existing.projeto_id is distinct from p_projeto_id or existing.cliente_id is distinct from p_cliente_id
   or existing.empresa_id is distinct from p_empresa_id then raise exception 'Identificador de divisão já usado com outros dados'; end if;
  select detected_seconds into remaining_seconds from public.activity_daily
   where profile_id=uid and day=p_day and context_key=p_context_key;
  return jsonb_build_object('request_id',existing.request_id,'child_entry_id',existing.child_entry_id,
   'split_seconds',existing.seconds,'remaining_seconds',coalesce(remaining_seconds,0));
 end if;
 select * into daily from public.activity_daily where profile_id=uid and day=p_day and context_key=p_context_key for update;
 if not found or daily.apontamento_id is null then raise exception 'Atividade confirmada não encontrada'; end if;
 if p_seconds>daily.confirmed_seconds or p_seconds>daily.detected_seconds then
  raise exception 'A divisão não pode ultrapassar o tempo confirmado disponível'; end if;
 select * into original from public.apontamentos where id=daily.apontamento_id and profile_id=uid for update;
 if not found or original.modo<>'manual' or original.status<>'finalizado'
  or original.approval_status not in ('aprovado','enviado') or original.timer_session_id is not null
  or original.capture_bucket_id is not null then raise exception 'O registro confirmado não pode ser dividido por este fluxo'; end if;
 if p_seconds>original.horas_gastas*3600+0.001 then raise exception 'A divisão excede as horas do apontamento'; end if;
 before_seconds:=daily.detected_seconds;
 remaining_seconds:=greatest(0,daily.detected_seconds-p_seconds);
 remaining_confirmed:=greatest(0,daily.confirmed_seconds-p_seconds);
 insert into public.activity_capture_splits(profile_id,request_id,day,context_key,source_entry_id,seconds,title,detail,
  projeto_id,cliente_id,empresa_id)
 values(uid,p_request_id,p_day,p_context_key,original.id,p_seconds,clean_title,clean_detail,
  p_projeto_id,p_cliente_id,p_empresa_id);
 insert into private.project_timer_write_context(transaction_id,profile_id,entry_id)
 values(txid_current(),uid,original.id) on conflict do nothing;
 if remaining_confirmed>0 then
  update public.apontamentos set horas_gastas=round(remaining_confirmed/3600,8)
   where id=original.id and profile_id=uid;
  if not found then raise exception 'O apontamento original não foi atualizado'; end if;
  update public.activity_daily set detected_seconds=remaining_seconds,confirmed_seconds=remaining_confirmed,updated_at=now()
   where profile_id=uid and day=p_day and context_key=p_context_key;
 else
  update public.activity_daily set detected_seconds=remaining_seconds,confirmed_seconds=0,
   apontamento_id=null,review_label=null,projeto_id=null,updated_at=now()
   where profile_id=uid and day=p_day and context_key=p_context_key;
  delete from public.apontamentos where id=original.id and profile_id=uid;
  if not found then raise exception 'O apontamento original não pôde ser substituído'; end if;
 end if;
 insert into public.apontamentos(id,profile_id,cliente_id,empresa_id,projeto_id,data,descricao,detalhe,
  horas_gastas,modo,status,approval_status,tipo)
 values(child_id,uid,p_cliente_id,p_empresa_id,p_projeto_id,p_day,clean_title,clean_detail,
  p_seconds/3600,'manual','finalizado',original.approval_status,record_tipo);
 update public.activity_capture_splits set child_entry_id=child_id
  where profile_id=uid and request_id=p_request_id;
 delete from private.project_timer_write_context where transaction_id=txid_current() and profile_id=uid and entry_id=original.id;
 return jsonb_build_object('request_id',p_request_id,'child_entry_id',child_id,'split_seconds',p_seconds,
  'source_total_seconds',before_seconds,'remaining_seconds',remaining_seconds);
end $function$;

notify pgrst,'reload schema';
commit;
