begin;
-- Minute suggestions require more precision than the legacy numeric(5,2) hours column.
drop view public.vw_horas_por_funcionario;
drop view public.vw_horas_por_cliente;
drop view public.vw_horas_por_projeto;
alter table public.apontamentos alter column horas_gastas type numeric(12,8);
create view public.vw_horas_por_funcionario with (security_invoker=true) as
 select pr.id as profile_id,pr.full_name as funcionario_nome,sum(a.horas_gastas) as total_horas
 from public.apontamentos a join public.profiles pr on pr.id=a.profile_id
 where a.status='finalizado' group by pr.id,pr.full_name;
create view public.vw_horas_por_cliente with (security_invoker=true) as
 select c.id as cliente_id,c.nome as cliente_nome,sum(a.horas_gastas) as total_horas
 from public.apontamentos a join public.clientes c on c.id=a.cliente_id
 where a.status='finalizado' group by c.id,c.nome;
create view public.vw_horas_por_projeto with (security_invoker=true) as
 select p.id as projeto_id,p.nome as projeto_nome,c.nome as cliente_nome,sum(a.horas_gastas) as total_horas
 from public.apontamentos a join public.projetos p on p.id=a.projeto_id join public.clientes c on c.id=p.cliente_id
 where a.status='finalizado' group by p.id,p.nome,c.nome;
revoke all on public.vw_horas_por_funcionario,public.vw_horas_por_cliente,public.vw_horas_por_projeto from public,anon,authenticated;
grant select on public.vw_horas_por_funcionario,public.vw_horas_por_cliente,public.vw_horas_por_projeto to authenticated;
alter table public.activity_suggestions drop constraint if exists activity_suggestions_state_check;
alter table public.activity_suggestions add constraint activity_suggestions_state_check check (state in ('sugerido','confirmado'));
alter table public.activity_suggestions add column projeto_id uuid references public.projetos(id) on delete restrict;
alter table public.activity_suggestions add column atividade text;
alter table public.activity_suggestions add column apontamento_id uuid unique references public.apontamentos(id) on delete restrict;
alter table public.activity_suggestions add column reviewed_at timestamptz;
alter table public.activity_suggestions add constraint activity_suggestions_review_valid check (
 (state='sugerido' and projeto_id is null and atividade is null and apontamento_id is null and reviewed_at is null)
 or (state='confirmado' and projeto_id is not null and nullif(btrim(atividade),'') is not null and apontamento_id is not null and reviewed_at is not null)
);
create index on public.activity_suggestions(profile_id,state,minute_start desc);

-- Only the two vetted RPCs may write captured suggestions.
revoke insert,update,delete on public.activity_suggestions from authenticated;
drop policy if exists own_suggestions_insert on public.activity_suggestions;
drop policy if exists own_suggestions_delete on public.activity_suggestions;
alter function public.ingest_activity_day(uuid,date,timestamptz,jsonb) security definer;
create or replace function public.ingest_activity_day(p_device uuid,p_day date,p_captured_at timestamptz,p_rows jsonb)
returns integer language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); n integer; row_data record;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_device is null or p_day is null or p_captured_at is null or p_rows is null then raise exception 'Parâmetros obrigatórios'; end if;
 if p_day>(now() at time zone 'UTC')::date or p_day<(now() at time zone 'UTC')::date-7 then raise exception 'Data fora do piloto (últimos 7 dias UTC)'; end if;
 if p_captured_at>now()+interval '5 minutes' or p_captured_at<now()-interval '1 hour' then raise exception 'Coleta expirada; execute novamente'; end if;
 if jsonb_typeof(p_rows)<>'array' or jsonb_array_length(p_rows)>1440 then raise exception 'Lote inválido'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 insert into public.capture_devices(profile_id,device_id) values(uid,p_device) on conflict(profile_id) do nothing;
 if not exists(select 1 from public.capture_devices where profile_id=uid and device_id=p_device) then raise exception 'Piloto limitado a um computador por usuário'; end if;
 if exists(select 1 from public.capture_days where profile_id=uid and day=p_day and captured_at>p_captured_at) then raise exception 'Coleta mais recente já recebida'; end if;
 for row_data in select * from jsonb_to_recordset(p_rows) as r(minute_start timestamptz,active_seconds numeric,project_hint text,app text,classification text)
 loop
  if row_data.minute_start is null or (row_data.minute_start at time zone 'UTC')::date<>p_day or row_data.minute_start>p_captured_at then raise exception 'Horário fora do lote'; end if;
 end loop;
 delete from public.activity_suggestions where profile_id=uid and state='sugerido' and minute_start>=p_day::timestamp at time zone 'UTC' and minute_start<(p_day+1)::timestamp at time zone 'UTC';
 insert into public.activity_suggestions(profile_id,device_id,minute_start,active_seconds,project_hint,app,classification)
 select uid,p_device,minute_start,active_seconds,project_hint,app,classification from jsonb_to_recordset(p_rows) as r(minute_start timestamptz,active_seconds numeric,project_hint text,app text,classification text)
 on conflict (profile_id,minute_start) do nothing;
 get diagnostics n=row_count;
 insert into public.capture_days(profile_id,day,captured_at) values(uid,p_day,p_captured_at)
 on conflict(profile_id,day) do update set captured_at=excluded.captured_at;
 return n;
end $$;
revoke all on function public.ingest_activity_day(uuid,date,timestamptz,jsonb) from public,anon;
grant execute on function public.ingest_activity_day(uuid,date,timestamptz,jsonb) to authenticated;

create function public.confirm_activity_suggestion(p_minute_start timestamptz,p_projeto_id uuid,p_atividade text)
returns uuid language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); suggestion public.activity_suggestions; project_client uuid; entry_id uuid; clean_activity text:=nullif(btrim(p_atividade),'');
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_minute_start is null or p_projeto_id is null or clean_activity is null or length(clean_activity)>160 then
  raise exception 'Informe sugestão, projeto e atividade válida (até 160 caracteres)';
 end if;
 select * into suggestion from public.activity_suggestions
 where profile_id=uid and minute_start=p_minute_start for update;
 if not found then raise exception 'Sugestão não encontrada'; end if;
 if suggestion.state<>'sugerido' then raise exception 'Sugestão já confirmada'; end if;
 if not private.can_read_project(p_projeto_id) then raise exception 'Projeto sem acesso'; end if;
 select cliente_id into project_client from public.projetos where id=p_projeto_id and status='em_andamento';
 if project_client is null then raise exception 'Projeto indisponível ou sem cliente'; end if;
 insert into public.apontamentos(profile_id,cliente_id,projeto_id,data,descricao,horas_gastas,modo,status,approval_status)
 values(uid,project_client,p_projeto_id,(suggestion.minute_start at time zone 'America/Sao_Paulo')::date,
 clean_activity,suggestion.active_seconds/3600,'manual','finalizado','rascunho')
 returning id into entry_id;
 update public.apontamentos set approval_status='enviado' where id=entry_id;
 update public.activity_suggestions set state='confirmado',projeto_id=p_projeto_id,atividade=clean_activity,
 apontamento_id=entry_id,reviewed_at=now()
 where profile_id=uid and minute_start=p_minute_start;
 return entry_id;
end $$;
revoke all on function public.confirm_activity_suggestion(timestamptz,uuid,text) from public,anon;
grant execute on function public.confirm_activity_suggestion(timestamptz,uuid,text) to authenticated;
commit;
