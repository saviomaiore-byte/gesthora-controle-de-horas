begin;
-- Keep old suggestions readable; a new capture can split a minute into several tools.
alter table public.activity_suggestions add column context_key text;
alter table public.activity_suggestions add column context_label text;
update public.activity_suggestions
 set context_key='legacy:'||md5(project_hint||':'||app),
 context_label=case when project_hint<>'A classificar' then project_hint else app end;
alter table public.activity_suggestions alter column context_key set not null;
alter table public.activity_suggestions alter column context_label set not null;
alter table public.activity_suggestions add constraint activity_suggestions_context_key_valid
 check(length(context_key) between 5 and 180 and context_key ~ '^(site|app|project|legacy):[a-z0-9._:-]+$');
alter table public.activity_suggestions add constraint activity_suggestions_context_label_valid
 check(length(btrim(context_label)) between 1 and 160);
alter table public.activity_suggestions drop constraint activity_suggestions_pkey;
alter table public.activity_suggestions add primary key(profile_id,minute_start,context_key);
alter table public.activity_suggestions drop constraint activity_suggestions_app_check;
alter table public.activity_suggestions add constraint activity_suggestions_app_check
 check(length(btrim(app)) between 1 and 80);
alter table public.activity_suggestions drop constraint activity_suggestions_review_valid;
alter table public.activity_suggestions add constraint activity_suggestions_review_valid check (
 (state='sugerido' and projeto_id is null and atividade is null and apontamento_id is null and reviewed_at is null)
 or (state='confirmado' and nullif(btrim(atividade),'') is not null and apontamento_id is not null and reviewed_at is not null)
);
-- Tool-only records are internal; client/project reports continue to contain linked records.
alter table public.apontamentos drop constraint chk_projeto_ou_cliente;
alter table public.apontamentos add constraint chk_projeto_ou_cliente check (
 projeto_id is not null or cliente_id is not null or
 (tipo='interno' and nullif(btrim(descricao),'') is not null)
);

create or replace function public.ingest_activity_day(p_device uuid,p_day date,p_captured_at timestamptz,p_rows jsonb)
returns integer language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); n integer; row_data record;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_device is null or p_day is null or p_captured_at is null or p_rows is null then raise exception 'Parâmetros obrigatórios'; end if;
 if p_day>(now() at time zone 'UTC')::date or p_day<(now() at time zone 'UTC')::date-7 then raise exception 'Data fora do piloto (últimos 7 dias UTC)'; end if;
 if p_captured_at>now()+interval '5 minutes' or p_captured_at<now()-interval '1 hour' then raise exception 'Coleta expirada; execute novamente'; end if;
 if jsonb_typeof(p_rows)<>'array' or jsonb_array_length(p_rows)>5000 then raise exception 'Lote inválido'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 insert into public.capture_devices(profile_id,device_id) values(uid,p_device) on conflict(profile_id) do nothing;
 if not exists(select 1 from public.capture_devices where profile_id=uid and device_id=p_device) then raise exception 'Piloto limitado a um computador por usuário'; end if;
 if exists(select 1 from public.capture_days where profile_id=uid and day=p_day and captured_at>p_captured_at) then raise exception 'Coleta mais recente já recebida'; end if;
 for row_data in select * from jsonb_to_recordset(p_rows) as r(minute_start timestamptz,active_seconds numeric,project_hint text,app text,classification text,context_key text,context_label text)
 loop
  if row_data.minute_start is null or (row_data.minute_start at time zone 'UTC')::date<>p_day or row_data.minute_start>p_captured_at then raise exception 'Horário fora do lote'; end if;
 end loop;
 if exists(
  select 1 from jsonb_to_recordset(p_rows) as r(minute_start timestamptz,active_seconds numeric)
  group by minute_start having sum(active_seconds)>60.001
 ) then raise exception 'Mais de 60 segundos no mesmo minuto'; end if;
 delete from public.activity_suggestions where profile_id=uid and state='sugerido'
 and minute_start>=p_day::timestamp at time zone 'UTC'
 and minute_start<(p_day+1)::timestamp at time zone 'UTC';
 insert into public.activity_suggestions(profile_id,device_id,minute_start,context_key,context_label,active_seconds,project_hint,app,classification)
 select uid,p_device,r.minute_start,
 coalesce(nullif(r.context_key,''),'legacy:'||md5(r.project_hint||':'||r.app)),
 coalesce(nullif(r.context_label,''),case when r.project_hint<>'A classificar' then r.project_hint else r.app end),
 r.active_seconds,r.project_hint,r.app,r.classification
 from jsonb_to_recordset(p_rows) as r(minute_start timestamptz,active_seconds numeric,project_hint text,app text,classification text,context_key text,context_label text)
 where not exists(select 1 from public.activity_suggestions old
  where old.profile_id=uid and old.minute_start=r.minute_start and old.state='confirmado' and old.context_key like 'legacy:%')
 on conflict (profile_id,minute_start,context_key) do nothing;
 get diagnostics n=row_count;
 insert into public.capture_days(profile_id,day,captured_at) values(uid,p_day,p_captured_at)
 on conflict(profile_id,day) do update set captured_at=excluded.captured_at;
 return n;
end $$;
revoke all on function public.ingest_activity_day(uuid,date,timestamptz,jsonb) from public,anon;
grant execute on function public.ingest_activity_day(uuid,date,timestamptz,jsonb) to authenticated;

create function public.confirm_activity_suggestion(p_minute_start timestamptz,p_context_key text,p_projeto_id uuid,p_atividade text)
returns uuid language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); suggestion public.activity_suggestions; project_client uuid; entry_id uuid; clean_activity text;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_minute_start is null or p_context_key is null then raise exception 'Informe a sugestão'; end if;
 select * into suggestion from public.activity_suggestions
 where profile_id=uid and minute_start=p_minute_start and context_key=p_context_key for update;
 if not found then raise exception 'Sugestão não encontrada'; end if;
 if suggestion.state<>'sugerido' then raise exception 'Sugestão já confirmada'; end if;
 clean_activity:=coalesce(nullif(btrim(p_atividade),''),suggestion.context_label);
 if length(clean_activity)>160 then raise exception 'Atividade muito longa'; end if;
 if p_projeto_id is not null then
  if not private.can_read_project(p_projeto_id) then raise exception 'Projeto sem acesso'; end if;
  select cliente_id into project_client from public.projetos where id=p_projeto_id and status='em_andamento';
  if project_client is null then raise exception 'Projeto indisponível ou sem cliente'; end if;
 end if;
 insert into public.apontamentos(profile_id,cliente_id,projeto_id,data,descricao,horas_gastas,modo,status,approval_status,tipo)
 values(uid,project_client,p_projeto_id,(suggestion.minute_start at time zone 'America/Sao_Paulo')::date,
 clean_activity,suggestion.active_seconds/3600,'manual','finalizado','rascunho',
 case when p_projeto_id is null then 'interno' else 'projeto' end)
 returning id into entry_id;
 update public.apontamentos set approval_status='enviado' where id=entry_id;
 update public.activity_suggestions set state='confirmado',projeto_id=p_projeto_id,atividade=clean_activity,
 apontamento_id=entry_id,reviewed_at=now()
 where profile_id=uid and minute_start=p_minute_start and context_key=p_context_key;
 return entry_id;
end $$;
revoke all on function public.confirm_activity_suggestion(timestamptz,text,uuid,text) from public,anon;
grant execute on function public.confirm_activity_suggestion(timestamptz,text,uuid,text) to authenticated;

-- Older open browser tabs can still confirm an unambiguous legacy minute.
create or replace function public.confirm_activity_suggestion(p_minute_start timestamptz,p_projeto_id uuid,p_atividade text)
returns uuid language plpgsql security definer set search_path='' as $$
declare key_ text; count_ integer;
begin
 select count(*),min(context_key) into count_,key_ from public.activity_suggestions
 where profile_id=auth.uid() and minute_start=p_minute_start and state='sugerido';
 if count_<>1 then raise exception 'Atualize a página para revisar este período'; end if;
 return public.confirm_activity_suggestion(p_minute_start,key_,p_projeto_id,p_atividade);
end $$;
revoke all on function public.confirm_activity_suggestion(timestamptz,uuid,text) from public,anon;
grant execute on function public.confirm_activity_suggestion(timestamptz,uuid,text) to authenticated;
commit;
