begin;
-- Private debit evidence prevents retries (including shrink/re-extension) from
-- charging the same legacy window twice. Daily V1 has no minute evidence.
create table private.legacy_timer_overlap_debits (
 profile_id uuid not null references public.profiles(id) on delete cascade,
 source_kind text not null check(source_kind in ('daily','suggestion')),
 source_key text not null,
 canonical_key text not null,
 covered tstzmultirange not null default '{}'::tstzmultirange,
 debited_seconds numeric not null default 0 check(debited_seconds>=0),
 last_transaction bigint not null,
 updated_at timestamptz not null default now(),
 primary key(profile_id,source_kind,source_key)
);
create index idx_legacy_timer_debit_canonical on private.legacy_timer_overlap_debits(profile_id,source_kind,canonical_key);
alter table private.legacy_timer_overlap_debits enable row level security;
revoke all on private.legacy_timer_overlap_debits from public,anon,authenticated;

create or replace function private.can_adjust_timer_entry(p_entry_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select auth.uid() is not null and private.current_role() is not null and exists(
  select 1 from private.project_timer_write_context c
  join public.apontamentos e on e.id=c.entry_id and e.profile_id=c.profile_id
  where c.transaction_id=txid_current() and c.profile_id=auth.uid() and c.entry_id=p_entry_id);
$$;
revoke all on function private.can_adjust_timer_entry(uuid) from public,anon,authenticated;
grant execute on function private.can_adjust_timer_entry(uuid) to authenticated;

create or replace function private.timer_capture_context_key(p_key text,p_label text)
returns text language sql immutable set search_path='' as $$
 select case
  when raw_key='site:localhost' and p_label ~* 'hour[ -]?counter' then 'project:hour-counter'
  when raw_key='site:preview--logistica-pactum.lovable.app' then 'project:pactum'
  when raw_key='site:claude.ai' then 'app:claude.exe'
  when raw_key='site:cursor.com' then 'app:cursor.exe'
  when raw_key in ('site:chatgpt.com','site:openai.com') then 'app:chatgpt.exe'
  else raw_key end
 from (select regexp_replace(p_key,'^(site:[a-z0-9.-]+):[0-9a-f]{16}$','\1') as raw_key) s;
$$;
revoke all on function private.timer_capture_context_key(text,text) from public,anon,authenticated;

create or replace function private.discount_legacy_timer_capture(p_entry_id uuid,p_inicio timestamptz,p_fim timestamptz)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 uid uuid:=auth.uid(); daily public.activity_daily; suggestion public.activity_suggestions;
 entry public.apontamentos; previous tstzmultirange; uncovered tstzmultirange;
 key_ text; seconds_ numeric; discount_ numeric; remaining numeric; source_remaining numeric; allocation public.activity_allocations; allocation_total numeric; allocation_budget numeric; allocation_left numeric; allocation_discount numeric;
 debits jsonb:='{}'::jsonb; evidence jsonb:='[]'::jsonb; ids jsonb:='[]'::jsonb; item record;
begin
 if not private.can_adjust_timer_entry(p_entry_id) or not exists(select 1 from public.apontamentos
  where id=p_entry_id and profile_id=uid and timer_session_id is not null and status='finalizado')
 then raise exception 'Ajuste de captura exige contexto privado de cronômetro'; end if;
 -- Caller owns the actor lock before any source/entry row lock.
 for daily in select * from public.activity_daily where profile_id=uid and detected_seconds>0
  and tstzrange(first_seen_at,last_seen_at+interval '1 minute','[)') && tstzrange(p_inicio,p_fim,'[)')
  order by day,context_key for update
 loop
  key_:=daily.day::text||'/'||daily.context_key;
  select covered into previous from private.legacy_timer_overlap_debits
   where profile_id=uid and source_kind='daily' and source_key=key_;
  uncovered:=tstzmultirange(tstzrange(daily.first_seen_at,daily.last_seen_at+interval '1 minute','[)')
    *tstzrange(p_inicio,p_fim,'[)'))-coalesce(previous,'{}'::tstzmultirange);
  if uncovered='{}'::tstzmultirange then continue; end if;
  -- Quantize cumulative coverage, not each adjustment, retaining fractional carry.
  select round(coalesce(sum(extract(epoch from(upper(r)-lower(r)))),0),3)
   into seconds_ from unnest(coalesce(previous,'{}'::tstzmultirange)+uncovered) r;
  seconds_:=seconds_-round(coalesce((select sum(extract(epoch from(upper(r)-lower(r))))
   from unnest(coalesce(previous,'{}'::tstzmultirange)) r),0),3);
  discount_:=least(daily.confirmed_seconds,seconds_);
  -- Product decision: an aggregate split has no destination interval evidence.
  -- Debit every allocation proportionally, at its stored millisecond precision.
  select coalesce(sum(seconds),0) into allocation_total from public.activity_allocations
   where profile_id=uid and day=daily.day and context_key=daily.context_key;
  if discount_>0 and allocation_total>0 then
   if allocation_total<>daily.confirmed_seconds or daily.apontamento_id is not null
   then raise exception 'Alocações e confirmação diária inconsistentes; ajuste cancelado'; end if;
   allocation_budget:=discount_; allocation_left:=allocation_total;
   for allocation in select * from public.activity_allocations
    where profile_id=uid and day=daily.day and context_key=daily.context_key order by id for update
   loop
    allocation_discount:=least(allocation.seconds,allocation_budget,
     greatest(round(allocation_budget*allocation.seconds/allocation_left,3),
      allocation_budget-(allocation_left-allocation.seconds),0));
    allocation_left:=allocation_left-allocation.seconds;
    allocation_budget:=allocation_budget-allocation_discount;
    if allocation_discount<=0 then continue; end if;
    insert into private.project_timer_write_context(transaction_id,profile_id,entry_id)
     values(txid_current(),uid,allocation.apontamento_id) on conflict do nothing;
    debits:=jsonb_set(debits,array[allocation.apontamento_id::text],to_jsonb(allocation_discount));
    if allocation_discount>=allocation.seconds then
     delete from public.activity_allocations where id=allocation.id;
    else
     update public.activity_allocations set seconds=seconds-allocation_discount where id=allocation.id;
    end if;
    evidence:=evidence||jsonb_build_array(jsonb_build_object('source','allocation','key',allocation.id,
     'discount_seconds',allocation_discount,'policy','proportional'));
   end loop;
   if allocation_budget<>0 then raise exception 'Rateio não conservou os segundos descontados'; end if;
  end if;
  if daily.apontamento_id is not null and discount_>0 then
   insert into private.project_timer_write_context(transaction_id,profile_id,entry_id)
    values(txid_current(),uid,daily.apontamento_id) on conflict do nothing;
   debits:=jsonb_set(debits,array[daily.apontamento_id::text],
    to_jsonb(greatest(coalesce((debits->>daily.apontamento_id::text)::numeric,0),discount_)));
  end if;
  insert into private.legacy_timer_overlap_debits(profile_id,source_kind,source_key,canonical_key,covered,debited_seconds,last_transaction)
   values(uid,'daily',key_,key_,coalesce(previous,'{}'::tstzmultirange)+uncovered,discount_,txid_current())
   on conflict(profile_id,source_kind,source_key) do update
    set covered=excluded.covered,debited_seconds=legacy_timer_overlap_debits.debited_seconds+excluded.debited_seconds,
        last_transaction=txid_current(),updated_at=now();
  update public.activity_daily set confirmed_seconds=confirmed_seconds-discount_,
   -- Suppress the same window from pending time too, so immediate confirmation
   -- cannot recreate the duplicate. V1 offline ingestion already filters timers.
   detected_seconds=greatest(confirmed_seconds-discount_,detected_seconds-least(detected_seconds,round(seconds_,3))),
   apontamento_id=case when confirmed_seconds-discount_<=0 then null else apontamento_id end,
   projeto_id=case when confirmed_seconds-discount_<=0 then null else projeto_id end,updated_at=now()
  where profile_id=uid and day=daily.day and context_key=daily.context_key;
  evidence:=evidence||jsonb_build_array(jsonb_build_object('source','daily','key',key_,'discount_seconds',discount_));
 end loop;
 for suggestion in select * from public.activity_suggestions where profile_id=uid
  and tstzrange(minute_start,minute_start+interval '1 minute','[)') && tstzrange(p_inicio,p_fim,'[)')
  order by minute_start,context_key for update
 loop
  key_:=extract(epoch from suggestion.minute_start)::text||'/'||suggestion.context_key;
  select covered into previous from private.legacy_timer_overlap_debits
   where profile_id=uid and source_kind='suggestion' and source_key=key_;
  uncovered:=tstzmultirange(tstzrange(suggestion.minute_start,suggestion.minute_start+interval '1 minute','[)')
    *tstzrange(p_inicio,p_fim,'[)'))-coalesce(previous,'{}'::tstzmultirange);
  select coalesce(sum(extract(epoch from(upper(r)-lower(r)))),0) into seconds_ from unnest(uncovered) r;
  discount_:=least(suggestion.active_seconds,seconds_);
  if discount_<=0 then continue; end if;
  if suggestion.state='confirmado' then
   insert into private.project_timer_write_context(transaction_id,profile_id,entry_id)
    values(txid_current(),uid,suggestion.apontamento_id) on conflict do nothing;
   -- If two legacy source tables reference one entry, charge it only once.
   debits:=jsonb_set(debits,array[suggestion.apontamento_id::text],
    to_jsonb(greatest(coalesce((debits->>suggestion.apontamento_id::text)::numeric,0),discount_)));
  end if;
  insert into private.legacy_timer_overlap_debits(profile_id,source_kind,source_key,canonical_key,covered,debited_seconds,last_transaction)
   values(uid,'suggestion',key_,extract(epoch from suggestion.minute_start)::text||'/'||private.timer_capture_context_key(suggestion.context_key,suggestion.context_label),coalesce(previous,'{}'::tstzmultirange)+uncovered,discount_,txid_current())
   on conflict(profile_id,source_kind,source_key) do update
    set covered=excluded.covered,debited_seconds=legacy_timer_overlap_debits.debited_seconds+excluded.debited_seconds,
        last_transaction=txid_current(),updated_at=now();
  if discount_>=suggestion.active_seconds then
   delete from public.activity_suggestions where profile_id=uid and minute_start=suggestion.minute_start and context_key=suggestion.context_key;
  else
   update public.activity_suggestions set active_seconds=active_seconds-discount_
    where profile_id=uid and minute_start=suggestion.minute_start and context_key=suggestion.context_key;
  end if;
  evidence:=evidence||jsonb_build_array(jsonb_build_object('source','suggestion','key',key_,'discount_seconds',discount_));
 end loop;
 for item in select key,value from jsonb_each_text(debits) order by key
 loop
  select * into entry from public.apontamentos where id=item.key::uuid and profile_id=uid for update;
  if not found or entry.timer_session_id is not null or entry.capture_bucket_id is not null
   or entry.modo<>'manual' or entry.status<>'finalizado' or entry.horas_gastas is null
  then raise exception 'Fonte de coleta antiga inconsistente; ajuste cancelado'; end if;
  remaining:=round(greatest(0,entry.horas_gastas-item.value::numeric/3600),8);
  -- Reuse the source's stored remainder to avoid cumulative 8-decimal hour
  -- rounding leaving a zero source linked to a microscopic official entry.
  select greatest(
   coalesce((select max(confirmed_seconds) from public.activity_daily where apontamento_id=entry.id),0),
   coalesce((select max(active_seconds) from public.activity_suggestions where apontamento_id=entry.id),0),
   coalesce((select max(seconds) from public.activity_allocations where apontamento_id=entry.id),0))
   into source_remaining;
  if abs(remaining-source_remaining/3600)<=0.00000002 then
   remaining:=round(source_remaining/3600,8); end if;
  if remaining<=0 then
   -- Do not remove an official entry still backing uncovered confirmed evidence.
   if exists(select 1 from public.activity_daily where apontamento_id=entry.id and confirmed_seconds>0)
    or exists(select 1 from public.activity_suggestions where apontamento_id=entry.id and state='confirmado')
    or exists(select 1 from public.activity_allocations where apontamento_id=entry.id)
   then raise exception 'Apontamento compartilhado ainda contém captura fora da sobreposição'; end if;
   delete from public.apontamentos where id=entry.id and profile_id=uid;
  else
   update public.apontamentos set horas_gastas=remaining where id=entry.id and profile_id=uid;
  end if;
  ids:=ids||jsonb_build_array(entry.id);
 end loop;
 return jsonb_build_object('entry_ids',ids,'sources',evidence,'daily_window_approximation',true);
end $$;
revoke all on function private.discount_legacy_timer_capture(uuid,timestamptz,timestamptz) from public,anon,authenticated;

CREATE OR REPLACE FUNCTION public.checar_acesso_apontamento()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare project_client uuid; reviewer boolean; daily public.activity_daily; bucket public.project_activity_buckets;
begin
 if auth.uid() is null or private.current_role() is null then
  raise exception 'Usuário sem acesso ativo';
 end if;
 if (tg_op='INSERT' and new.capture_bucket_id is not null)
    or (tg_op='UPDATE' and new.capture_bucket_id is distinct from old.capture_bucket_id) then
  if not private.can_sync_project_bucket(new.id,new.capture_bucket_id) then
   raise exception 'Fonte de captura só pode ser vinculada pelo sincronizador'; end if;
 end if;
 if tg_op='UPDATE' and old.capture_bucket_id is not null
    and not private.can_sync_project_bucket(old.id,old.capture_bucket_id)
    and row(new.projeto_id,new.data,new.modo,new.status,new.approval_status,new.horas_gastas,new.descricao)
       is distinct from row(old.projeto_id,old.data,old.modo,old.status,old.approval_status,old.horas_gastas,old.descricao) then
  raise exception 'Registro calculado pelo bucket não pode ser reaberto ou reclassificado';
 end if;
 if tg_op='UPDATE' then
  if new.profile_id is distinct from old.profile_id then raise exception 'Titular não pode ser alterado'; end if;
  reviewer:=private.can_review_user(old.profile_id);
  if old.approval_status='aprovado' then
   -- Transaction capability: only legacy capture reduction, preserving review.
   if private.can_adjust_timer_entry(old.id)
      and old.profile_id=auth.uid() and old.timer_session_id is null
      and old.capture_bucket_id is null and old.modo='manual' and old.status='finalizado'
      and new.horas_gastas>=0 and new.horas_gastas<=old.horas_gastas
      and (to_jsonb(new)-array['horas_gastas','updated_at'])
          = (to_jsonb(old)-array['horas_gastas','updated_at']) then return new; end if;
   -- The approved manual timer must match the receipt updated by this RPC.
   if private.can_adjust_timer_entry(old.id) and old.profile_id=auth.uid()
      and old.timer_session_id is not null and old.modo='ponto' and old.status='finalizado'
      and (to_jsonb(new)-array['hora_inicio','hora_fim','horas_gastas','data','timer_seconds','updated_at'])
          = (to_jsonb(old)-array['hora_inicio','hora_fim','horas_gastas','data','timer_seconds','updated_at'])
      and exists(select 1 from public.project_timer_sessions s where s.id=old.timer_session_id
       and s.profile_id=auth.uid() and s.started_at=new.hora_inicio and s.stopped_at=new.hora_fim
       and abs(new.horas_gastas-s.total_seconds/3600)<0.00000001
       and new.data=(s.started_at at time zone 'America/Sao_Paulo')::date)
   then return new; end if;
   -- Preserva a sincronização da coleta automática já permitida pela função vigente.
   select * into daily from public.activity_daily where apontamento_id=old.id;
   if found and old.profile_id=auth.uid() and daily.profile_id=auth.uid()
      and new.horas_gastas>=old.horas_gastas
      and abs(new.horas_gastas-daily.confirmed_seconds/3600)<0.00000001
      and new.descricao=daily.review_label and new.data=daily.day
      and (to_jsonb(new)-array['horas_gastas','descricao','updated_at'])
          = (to_jsonb(old)-array['horas_gastas','descricao','updated_at']) then return new; end if;
   -- Only a private transaction capability may synchronize a V2 bucket.
   select * into bucket from public.project_activity_buckets where id=old.capture_bucket_id
    and apontamento_id=old.id and profile_id=auth.uid();
   if found and private.can_sync_project_bucket(old.id,bucket.id)
      and new.profile_id=auth.uid() and new.projeto_id=bucket.projeto_id
      and new.data=bucket.day and new.descricao=bucket.review_label
      and abs(new.horas_gastas-bucket.accounted_seconds/3600)<0.00000001
      and (to_jsonb(new)-array['horas_gastas','descricao','updated_at'])
          = (to_jsonb(old)-array['horas_gastas','descricao','updated_at'])
   then return new; end if;
   -- Exceção: titular ajustando janela de horário e/ou classificação —
   -- projeto_id agora incluído: o destino inteiro (projeto/cliente/empresa/
   -- tipo) pode ser reclassificado depois de aprovado, não só cliente/
   -- empresa/tipo. A derivação/validação do novo projeto acontece mais
   -- abaixo, no bloco incondicional que já existia para INSERT.
   if new.profile_id=auth.uid()
      and new.approval_status=old.approval_status
      and (to_jsonb(new)-array['hora_inicio','hora_fim','horas_gastas','empresa_id','cliente_id','tipo','projeto_id'])
          is not distinct from (to_jsonb(old)-array['hora_inicio','hora_fim','horas_gastas','empresa_id','cliente_id','tipo','projeto_id'])
   then
    if new.horas_gastas is distinct from old.horas_gastas then raise exception 'A duração total não pode mudar; apenas o horário'; end if;
    if (new.hora_inicio is null)<>(new.hora_fim is null) then raise exception 'Informe início e fim juntos'; end if;
    if new.hora_inicio is not null and new.hora_fim<=new.hora_inicio
     then raise exception 'O fim precisa ser depois do início'; end if;
    new.reviewed_by:=old.reviewed_by;new.reviewed_at:=old.reviewed_at;new.rejection_reason:=old.rejection_reason;
   elsif private.current_role()<>'admin' or new.approval_status<>'rascunho' or
      (to_jsonb(new)-array['approval_status','reviewed_by','reviewed_at','rejection_reason'])
      is distinct from (to_jsonb(old)-array['approval_status','reviewed_by','reviewed_at','rejection_reason'])
   then raise exception 'Reabra o registro aprovado antes de editar';
   else
    new.reviewed_by:=null; new.reviewed_at:=null; new.rejection_reason:=null;
   end if;
  elsif new.approval_status in ('aprovado','rejeitado') and new.approval_status is distinct from old.approval_status then
   if not reviewer or old.approval_status<>'enviado' then raise exception 'Revisão não autorizada'; end if;
   if (to_jsonb(new)-array['approval_status','reviewed_by','reviewed_at','rejection_reason'])
      is distinct from (to_jsonb(old)-array['approval_status','reviewed_by','reviewed_at','rejection_reason'])
   then raise exception 'Revisão não pode alterar os dados da atividade'; end if;
   if new.approval_status='rejeitado' and nullif(trim(new.rejection_reason),'') is null
   then raise exception 'Informe o motivo da rejeição'; end if;
   new.reviewed_by:=auth.uid();new.reviewed_at:=now();
  else
   if old.approval_status='enviado' and not (private.can_adjust_timer_entry(old.id)
      and old.profile_id=auth.uid() and old.timer_session_id is null
      and old.capture_bucket_id is null and old.modo='manual' and old.status='finalizado'
      and new.horas_gastas>=0 and new.horas_gastas<=old.horas_gastas
      and (to_jsonb(new)-array['horas_gastas','updated_at'])
          = (to_jsonb(old)-array['horas_gastas','updated_at'])) then raise exception 'Registro enviado está bloqueado para edição'; end if;
   if new.profile_id<>auth.uid() and private.current_role()<>'admin' then raise exception 'Somente o titular ou administrador pode editar'; end if;
   if new.approval_status not in ('rascunho','enviado','rejeitado') then raise exception 'Transição inválida'; end if;
   new.reviewed_by:=old.reviewed_by;new.reviewed_at:=old.reviewed_at;new.rejection_reason:=old.rejection_reason;
  end if;
 else
  new.reviewed_by:=null;new.reviewed_at:=null;new.rejection_reason:=null;
 end if;
 if new.approval_status='enviado' and new.status<>'finalizado' then raise exception 'Finalize antes de enviar'; end if;
 -- Approval-only updates must not SELECT a project hidden from the reviewer.
 if new.projeto_id is not null and (tg_op='INSERT' or new.projeto_id is distinct from old.projeto_id) then
  select cliente_id into project_client from public.projetos where id=new.projeto_id;
  if not found then raise exception 'Projeto inexistente ou sem acesso'; end if;
  if project_client is not null then
   if new.cliente_id is null then new.cliente_id:=project_client;
   elsif new.cliente_id<>project_client then raise exception 'Cliente não corresponde ao projeto'; end if;
  end if;
 end if;
 if new.cliente_id is not null and not private.can_read_client(new.cliente_id) then raise exception 'Cliente sem acesso'; end if;
 return new;
end $function$;

CREATE OR REPLACE FUNCTION private.exclude_timer_review_overlap()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare ending timestamptz;
begin
 if private.can_adjust_timer_entry(new.id) then return new; end if;
 if new.modo<>'ponto' or new.hora_inicio is null then return new; end if;
 if tg_op='UPDATE' and row(new.hora_inicio,new.hora_fim,new.status) is not distinct from row(old.hora_inicio,old.hora_fim,old.status) then return new; end if;
 ending:=case when new.status='em_andamento' then null else new.hora_fim end;
 if new.status not in ('em_andamento','finalizado') or (new.status='finalizado' and ending is null) then return new; end if;
 if exists(select 1 from public.activity_daily where profile_id=new.profile_id and confirmed_seconds>0
   and tstzrange(first_seen_at,last_seen_at+interval '1 minute','[)') && tstzrange(new.hora_inicio,ending,'[)')) then
  raise exception 'Intervalo já confirmado pela captura antiga; corrija o registro antes de iniciar este cronômetro'; end if;
 if exists(select 1 from public.activity_suggestions where profile_id=new.profile_id and state='confirmado'
   and tstzrange(minute_start,minute_start+interval '1 minute','[)') && tstzrange(new.hora_inicio,ending,'[)')) then
  raise exception 'Intervalo já confirmado por sugestão antiga; corrija o registro antes de iniciar este cronômetro'; end if;
 delete from public.activity_daily where profile_id=new.profile_id and confirmed_seconds=0 and apontamento_id is null
  and tstzrange(first_seen_at,last_seen_at+interval '1 minute','[)') && tstzrange(new.hora_inicio,ending,'[)');
 delete from public.activity_suggestions where profile_id=new.profile_id and state='sugerido'
  and tstzrange(minute_start,minute_start+interval '1 minute','[)') && tstzrange(new.hora_inicio,ending,'[)');
 return new;
end $function$;

CREATE OR REPLACE FUNCTION private.guard_legacy_suggestion_timer()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 -- Only a source debit recorded by the timer RPC in this transaction may
 -- reduce a surviving partial minute that still intersects the manual timer.
 if tg_op='UPDATE' and new.profile_id=auth.uid() and private.current_role() is not null
  and new.active_seconds<old.active_seconds
  and (to_jsonb(new)-'active_seconds')=(to_jsonb(old)-'active_seconds')
  and exists(select 1 from private.legacy_timer_overlap_debits d
   where d.profile_id=auth.uid() and d.source_kind='suggestion'
    and d.source_key=extract(epoch from new.minute_start)::text||'/'||new.context_key
    and d.last_transaction=txid_current())
  and exists(select 1 from private.project_timer_write_context c join public.apontamentos e on e.id=c.entry_id
   where c.transaction_id=txid_current() and c.profile_id=auth.uid() and e.profile_id=auth.uid()
    and e.timer_session_id is not null)
 then return new; end if;
 perform pg_advisory_xact_lock(hashtextextended(new.profile_id::text,0));
 if private.timer_overlaps_capture(new.minute_start,new.minute_start+interval '1 minute') then
  if tg_op='INSERT' and new.state='sugerido' then return null; end if;
  raise exception 'Sugestão coincide com cronômetro manual'; end if;
 return new;
end $function$;

CREATE OR REPLACE FUNCTION public.ajustar_horario_cronometro(p_entry_id uuid, p_inicio timestamp with time zone, p_fim timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare e public.apontamentos; s public.project_timer_sessions; n integer; segundos numeric; legacy_debits jsonb;
begin
 if auth.uid() is null or private.current_role() is null then
  raise exception 'Usuário sem acesso ativo'; end if;
 if p_inicio is null or p_fim is null or not isfinite(p_inicio) or not isfinite(p_fim) then
  raise exception 'Informe início e fim'; end if;
 if p_fim <= p_inicio then raise exception 'O fim precisa ser depois do início'; end if;

 -- Captura e Parar cronômetro usam este bloqueio antes de qualquer linha.
 -- SELECT FOR UPDATE primeiro inverteria a ordem e poderia travar a captura.
 perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text,0));

 select * into e from public.apontamentos
  where id=p_entry_id and profile_id=auth.uid() for update;
 if not found then raise exception 'Registro não encontrado'; end if;
 if e.timer_session_id is null then raise exception 'Este registro não é de cronômetro'; end if;
 if e.status<>'finalizado' then raise exception 'Pare o cronômetro antes de ajustar o horário'; end if;

 -- Nem uma sessão originalmente única pode virar vários dias neste caminho.
 -- O limite final é exclusivo, portanto terminar exatamente à meia-noite é válido.
 if (p_inicio at time zone 'America/Sao_Paulo')::date
   <>((p_fim-interval '1 microsecond') at time zone 'America/Sao_Paulo')::date then
  raise exception 'Intervalo atravessa a virada do dia; ajuste indisponível'; end if;

 -- Sessão dividida na virada do dia tem mais de um apontamento; redistribuir
 -- por dia é outro problema e não entra por engano neste caminho.
 select count(*) into n from public.apontamentos where timer_session_id=e.timer_session_id;
 if n<>1 then raise exception 'Sessão dividida entre dias; ajuste indisponível'; end if;

 select * into s from public.project_timer_sessions
  where id=e.timer_session_id and profile_id=auth.uid() for update;
 if not found then raise exception 'Sessão do cronômetro não encontrada'; end if;

 segundos:=extract(epoch from(p_fim-p_inicio));

 -- O contexto de escrita é o que o guard reconhece como alteração autorizada.
 insert into private.project_timer_write_context(transaction_id,profile_id,entry_id)
  values(txid_current(),auth.uid(),e.id);

 legacy_debits:=private.discount_legacy_timer_capture(e.id,p_inicio,p_fim);

 update public.project_timer_sessions
  set started_at=p_inicio, stopped_at=p_fim, total_seconds=segundos,
      result=coalesce(result,'{}'::jsonb)||jsonb_build_object(
       'adjusted_at',now(),'started_at',p_inicio,'stopped_at',p_fim,
       'total_seconds',segundos,'legacy_capture_adjustments',
       coalesce(s.result->'legacy_capture_adjustments','[]'::jsonb)||jsonb_build_array(
        legacy_debits||jsonb_build_object('adjusted_at',now(),'started_at',p_inicio,'stopped_at',p_fim)))
  where id=s.id;

 update public.apontamentos
  set hora_inicio=p_inicio, hora_fim=p_fim, horas_gastas=segundos/3600.0,
      data=(p_inicio at time zone 'America/Sao_Paulo')::date
  where id=e.id;

 delete from private.project_timer_write_context
  where transaction_id=txid_current() and profile_id=auth.uid()
   and (entry_id=e.id or entry_id in(select value::uuid from jsonb_array_elements_text(legacy_debits->'entry_ids')));

 return jsonb_build_object('entry_id',e.id,'timer_session_id',s.id,
                           'started_at',p_inicio,'stopped_at',p_fim,
                           'total_seconds',segundos,'legacy_capture_adjustments',legacy_debits);
end $function$;
CREATE OR REPLACE FUNCTION private.guard_activity_allocation_entry()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if private.can_adjust_timer_entry(old.id) and old.profile_id=auth.uid()
  and new.horas_gastas>=0 and new.horas_gastas<=old.horas_gastas
  and (to_jsonb(new)-array['horas_gastas','updated_at'])=(to_jsonb(old)-array['horas_gastas','updated_at'])
  and exists(select 1 from public.activity_allocations a where a.apontamento_id=old.id
   and a.profile_id=auth.uid() and abs(new.horas_gastas-a.seconds/3600)<0.00000001)
 then return new; end if;
 if exists(select 1 from public.activity_allocations where apontamento_id=old.id) and
  row(new.profile_id,new.data,new.horas_gastas,new.descricao,new.modo,new.status,new.approval_status,new.projeto_id,new.cliente_id,new.empresa_id)
  is distinct from row(old.profile_id,old.data,old.horas_gastas,old.descricao,old.modo,old.status,old.approval_status,old.projeto_id,old.cliente_id,old.empresa_id) then
  raise exception 'Apontamento calculado pela alocação não pode ser reaberto ou alterado; use as alocações'; end if;
 return new;
end $function$;

-- Persistent suppression survives shrinking the timer and offline V1 resends.
CREATE OR REPLACE FUNCTION private.ingest_activity_day_before_timers(p_device uuid, p_day date, p_captured_at timestamp with time zone, p_rows jsonb)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare uid uuid:=auth.uid(); n integer;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_device is null or p_day is null or p_captured_at is null or p_rows is null then raise exception 'Parâmetros obrigatórios'; end if;
 if p_day>(now() at time zone 'America/Sao_Paulo')::date or p_day<(now() at time zone 'America/Sao_Paulo')::date-7 then raise exception 'Data fora dos últimos 7 dias'; end if;
 if p_captured_at>now()+interval '5 minutes' or p_captured_at<now()-interval '1 hour' then raise exception 'Coleta expirada'; end if;
 if jsonb_typeof(p_rows)<>'array' or jsonb_array_length(p_rows)>5000 then raise exception 'Lote inválido'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 insert into public.capture_devices(profile_id,device_id) values(uid,p_device) on conflict(profile_id) do nothing;
 if not exists(select 1 from public.capture_devices where profile_id=uid and device_id=p_device) then raise exception 'Computador não vinculado'; end if;
 if exists(select 1 from public.project_activity_buckets where profile_id=uid and day=p_day) then
  raise exception 'Dia já usa captura V2; não misture fontes'; end if;
 if exists(select 1 from public.capture_days where profile_id=uid and day=p_day and captured_at>p_captured_at) then raise exception 'Coleta mais recente já recebida'; end if;
 if exists(
  select 1 from jsonb_to_recordset(p_rows) as r(minute_start timestamptz,active_seconds numeric,context_key text,context_label text,app text,project_hint text)
  where r.minute_start is null or (r.minute_start at time zone 'America/Sao_Paulo')::date<>p_day
   or r.minute_start>p_captured_at or r.active_seconds is null or r.active_seconds<=0 or r.active_seconds>60
   or r.context_key is null or r.context_key !~ '^(site|app|project|legacy):[a-z0-9._:-]+$'
   or length(r.context_key)>180 or nullif(btrim(r.context_label),'') is null or length(r.context_label)>160
   or nullif(btrim(r.app),'') is null or length(r.app)>80
   or r.project_hint not in ('Pactum Logista Hub','Hour Counter','A classificar')
 ) then raise exception 'Lote contém contexto inválido'; end if;
 if exists(
  select 1 from jsonb_to_recordset(p_rows) as r(minute_start timestamptz,active_seconds numeric)
  group by minute_start having sum(active_seconds)>60.001
 ) then raise exception 'Mais de 60 segundos no mesmo minuto'; end if;
 delete from public.activity_daily d
 where d.profile_id=uid and d.day=p_day and d.confirmed_seconds=0 and d.apontamento_id is null;

 with source_rows as (
  select r.minute_start,r.active_seconds,r.context_label,r.app,r.project_hint,
   regexp_replace(r.context_key,'^(site:[a-z0-9.-]+):[0-9a-f]{16}$','\1') as raw_key
  from jsonb_to_recordset(p_rows) as r(minute_start timestamptz,active_seconds numeric,context_key text,context_label text,app text,project_hint text)
 ), normalized as (
  select minute_start,active_seconds,context_label,app,project_hint,
   case
    when raw_key='site:localhost' and context_label ~* 'hour[ -]?counter' then 'project:hour-counter'
    when raw_key='site:preview--logistica-pactum.lovable.app' then 'project:pactum'
    when raw_key='site:claude.ai' then 'app:claude.exe'
    when raw_key='site:cursor.com' then 'app:cursor.exe'
    when raw_key in ('site:chatgpt.com','site:openai.com') then 'app:chatgpt.exe'
    else raw_key end as stable_key
  from source_rows
  where not (
   raw_key in ('app:applicationframehost.exe','app:chatgptinstaller.exe','app:searchhost.exe',
    'app:startmenuexperiencehost.exe','app:shellhost.exe','app:shellexperiencehost.exe',
    'app:pickerhost.exe','app:openwith.exe','app:unknown')
   or raw_key ~ '^app:.*setup.*\.tmp$'
   or raw_key in ('site:bing.com','site:www.bing.com','site:google.com','site:www.google.com',
    'site:duckduckgo.com','site:search.yahoo.com')
   or context_label ~* '\m(pesquisar|login)\M'
  )
 ), normalized_minutes as (
  -- Different raw URL hashes can normalize to one context in the same minute.
  -- Aggregate them before applying the window debit exactly once.
  select minute_start,stable_key,sum(active_seconds) as active_seconds,
   (array_agg(context_label order by context_label))[1] as context_label,
   (array_agg(app order by app))[1] as app,
   (array_agg(project_hint order by project_hint))[1] as project_hint
  from normalized group by minute_start,stable_key
 ), unsuppressed as (
  select n.minute_start,n.context_label,n.app,n.project_hint,n.stable_key,
   greatest(0,n.active_seconds-greatest(
    coalesce((select sum(extract(epoch from(upper(r)-lower(r)))) from private.legacy_timer_overlap_debits d,
     lateral unnest(d.covered*tstzmultirange(tstzrange(n.minute_start,n.minute_start+interval '1 minute','[)'))) r
     where d.profile_id=uid and d.source_kind='daily' and d.source_key=p_day::text||'/'||n.stable_key),0),
    -- Each suggestion has distinct raw identity. Its actual debit, rather than
    -- repeatedly subtracting a shared window, survives normalized key collisions.
    coalesce((select sum(d.debited_seconds) from private.legacy_timer_overlap_debits d
     where d.profile_id=uid and d.source_kind='suggestion'
      and d.canonical_key=extract(epoch from n.minute_start)::text||'/'||n.stable_key),0)
   )) as active_seconds
  from normalized_minutes n
 ), aggregate_rows as (
  select stable_key,(array_agg(context_label order by minute_start desc))[1] as context_label,
   (array_agg(app order by minute_start desc))[1] as app,
   (array_agg(project_hint order by minute_start desc))[1] as project_hint,
   sum(active_seconds)::numeric(12,3) as detected_seconds,
   min(minute_start) as first_seen_at,max(minute_start) as last_seen_at
  from unsuppressed where active_seconds>0 group by stable_key
 )
 insert into public.activity_daily(profile_id,day,context_key,context_label,app,project_hint,detected_seconds,first_seen_at,last_seen_at)
 select uid,p_day,stable_key,context_label,app,project_hint,detected_seconds,first_seen_at,last_seen_at from aggregate_rows
 on conflict(profile_id,day,context_key) do update set
  context_label=excluded.context_label,app=excluded.app,project_hint=excluded.project_hint,
  detected_seconds=greatest(excluded.detected_seconds,public.activity_daily.confirmed_seconds),
  first_seen_at=excluded.first_seen_at,last_seen_at=excluded.last_seen_at,updated_at=now();
 get diagnostics n=row_count;
 insert into public.capture_days(profile_id,day,captured_at) values(uid,p_day,p_captured_at)
 on conflict(profile_id,day) do update set captured_at=excluded.captured_at;
 return n;
end $function$;
commit;
