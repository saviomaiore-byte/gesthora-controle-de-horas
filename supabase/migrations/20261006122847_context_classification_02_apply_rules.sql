begin;

-- Fase 3 da classificação de contextos: confirm_daily_activity passa a
-- consultar a regra pessoal ativa (activity_context_rules) quando a chamada
-- não informa nenhum destino explícito. allocate_context_time continua
-- exigindo destino explícito por parte — dividir é uma escolha deliberada,
-- uma regra só guarda um destino por context_key.
--
-- Operates on private.confirm_daily_activity directly: the function already
-- lives in the private schema (moved there by
-- 20261005200327_context_classification_01_rules_allocations.sql), with
-- public.confirm_daily_activity as an unchanged SECURITY INVOKER wrapper that
-- forwards to it. Same 6-arg signature, so this is a genuine replace, not a
-- new overload.
--
-- Error handling per spec: a rule whose destino is no longer accessible (the
-- project was archived/lost access, the client/company access was revoked)
-- does not block the confirmation — it deactivates the stale rule and falls
-- back to no destino, leaving the time pending for the user to classify by
-- hand, exactly like a context with no rule at all.
create or replace function private.confirm_daily_activity(
  p_day date, p_context_key text, p_title text,
  p_projeto_id uuid default null, p_cliente_id uuid default null, p_empresa_id uuid default null
) returns uuid language plpgsql security definer set search_path='' as $$
declare
  uid uuid:=auth.uid(); activity public.activity_daily; clean_title text:=nullif(btrim(p_title),'');
  dest private.activity_destination; entry_id uuid; existing_entry public.apontamentos;
  rule public.activity_context_rules; effective_projeto_id uuid:=p_projeto_id;
begin
  if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
  if p_day is null or p_context_key is null or clean_title is null or length(clean_title)>160 then
    raise exception 'Título inválido';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
  if exists(select 1 from public.project_activity_buckets where profile_id=uid and day=p_day) then
    raise exception 'Dia já usa captura V2; não confirme novamente pela V1';
  end if;
  if exists(select 1 from public.activity_allocations
            where profile_id=uid and day=p_day and context_key=p_context_key) then
    raise exception 'Este contexto já foi dividido em alocações; edite pelas alocações';
  end if;
  select * into activity from public.activity_daily
    where profile_id=uid and day=p_day and context_key=p_context_key for update;
  if not found then raise exception 'Registro diário não encontrado'; end if;
  if activity.detected_seconds<=activity.confirmed_seconds then raise exception 'Não há tempo novo para confirmar'; end if;
  if activity.apontamento_id is not null then
    select * into existing_entry from public.apontamentos
      where id=activity.apontamento_id and profile_id=uid and approval_status='aprovado' for update;
    if not found then raise exception 'Apontamento oficial não encontrado'; end if;
    -- A null p_projeto_id on a growth reconfirm means "no destino change
    -- requested", not "clear the destino" — symmetric with how p_cliente_id
    -- and p_empresa_id are already treated below. Without this guard, a
    -- context first confirmed through an auto-applied rule (projeto filled
    -- in without the caller ever passing it) could never be reconfirmed by a
    -- caller that, as usual, passes no destino again.
    if (p_projeto_id is not null and p_projeto_id is distinct from activity.projeto_id)
      or (p_cliente_id is not null and p_cliente_id is distinct from existing_entry.cliente_id)
      or (p_empresa_id is not null and p_empresa_id is distinct from existing_entry.empresa_id)
      or (p_projeto_id is not null)::int+(p_cliente_id is not null)::int+(p_empresa_id is not null)::int>1 then
      raise exception 'Destino já definido para este apontamento';
    end if;
    update public.activity_daily set confirmed_seconds=detected_seconds,review_label=clean_title,updated_at=now()
      where profile_id=uid and day=p_day and context_key=p_context_key;
    update public.apontamentos set horas_gastas=activity.detected_seconds/3600,descricao=clean_title
      where id=activity.apontamento_id and profile_id=uid and data=p_day and approval_status='aprovado';
    if not found then raise exception 'Apontamento oficial não encontrado'; end if;
    return activity.apontamento_id;
  end if;
  if p_projeto_id is null and p_cliente_id is null and p_empresa_id is null then
    select * into rule from public.activity_context_rules
      where profile_id=uid and context_key=p_context_key and ativo limit 1;
    if found then
      begin
        -- A stored rule carries all three columns for a project-based rule
        -- (projeto_id plus the client/company it had at save time), but
        -- resolve_activity_destination requires exactly one anchor and
        -- re-derives the rest itself. Reconstruct the single original anchor
        -- instead of replaying every stored column.
        dest:=private.resolve_activity_destination(
          rule.projeto_id,
          case when rule.projeto_id is null then rule.cliente_id end,
          case when rule.projeto_id is null and rule.cliente_id is null then rule.empresa_id end);
        effective_projeto_id:=rule.projeto_id;
        update public.activity_context_rules set last_used_at=now()
          where profile_id=uid and context_key=p_context_key;
      exception when raise_exception then
        update public.activity_context_rules set ativo=false
          where profile_id=uid and context_key=p_context_key;
        dest:=private.resolve_activity_destination(null,null,null);
        effective_projeto_id:=null;
      end;
    else
      dest:=private.resolve_activity_destination(null,null,null);
    end if;
  else
    dest:=private.resolve_activity_destination(p_projeto_id,p_cliente_id,p_empresa_id);
  end if;
  insert into public.apontamentos(profile_id,cliente_id,projeto_id,empresa_id,data,descricao,horas_gastas,modo,status,approval_status,tipo)
  values(uid,dest.cliente_id,effective_projeto_id,dest.empresa_id,p_day,clean_title,activity.detected_seconds/3600,'manual','finalizado','aprovado',dest.tipo)
  returning id into entry_id;
  update public.activity_daily set confirmed_seconds=detected_seconds,review_label=clean_title,
    apontamento_id=entry_id,projeto_id=effective_projeto_id,updated_at=now()
  where profile_id=uid and day=p_day and context_key=p_context_key;
  return entry_id;
end $$;

commit;
