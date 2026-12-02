-- Captura V2 ganha destino cliente/empresa, não só projeto, e ganha a divisão
-- de tempo pendente (split_v2_pending_activity, que a interface já chamava sem
-- existir no banco).
--
-- Rebase do antigo 20261015150000_v2_activity_cliente_empresa_destino.sql, que
-- nunca foi aplicado e ficou desatualizado: as duas funções reconcile vivas
-- ganharam private.record_edits/sync_edited_record (migração 20261015172105,
-- aplicada sem arquivo) e a constraint viva project_activity_buckets_check
-- ganhou "or registered_at is not null". Recriar as funções a partir daquele
-- arquivo apagaria as duas coisas; aqui elas são remendadas sobre o texto
-- vigente, com contagem verificada.

-- ── Schema ────────────────────────────────────────────────────────────────
-- "review_*" em activity_capture_segments já existia só para projeto; agora
-- existe o par equivalente para cliente/empresa. No máximo um dos três.
alter table public.activity_capture_segments
 add column review_cliente_id uuid references public.clientes(id),
 add column review_empresa_id uuid references public.empresas(id);
alter table public.activity_capture_segments add constraint activity_segment_review_destino_unico
 check(num_nonnulls(review_projeto_id,review_cliente_id,review_empresa_id)<=1);

-- project_activity_buckets ganha as mesmas duas colunas. Não reaproveita a
-- coluna "cliente_id" já existente: aquela guarda o cliente vinculado a um
-- PROJETO (projeto_clientes), conceito diferente de "este bucket não tem
-- projeto nenhum, o destino é diretamente este cliente/empresa".
alter table public.project_activity_buckets
 add column review_cliente_id uuid references public.clientes(id),
 add column review_empresa_id uuid references public.empresas(id);

alter table public.project_activity_buckets drop constraint project_activity_buckets_unique_slot;
alter table public.project_activity_buckets add constraint project_activity_buckets_unique_slot
 unique nulls not distinct(profile_id,device_id,day,projeto_id,cliente_id,review_cliente_id,review_empresa_id,context_key);

-- "or registered_at is not null" é da constraint vigente e fica preservado.
alter table public.project_activity_buckets drop constraint project_activity_buckets_check;
alter table public.project_activity_buckets add constraint project_activity_buckets_check
 check(projeto_id is not null or review_cliente_id is not null or review_empresa_id is not null
       or apontamento_id is null or registered_at is not null);

-- ── reconcile_activity_segments (ingestão do dispositivo) ──────────────────
-- Só o alvo do "on conflict" muda: é a constraint única que acabou de ganhar
-- duas colunas. O resto do corpo, inclusive o desvio de record_edits, fica.
do $mig$
declare def text; alvo text; troca text;
begin
 alvo:=$a$ on conflict(profile_id,device_id,day,projeto_id,cliente_id,context_key) do update set$a$;
 troca:=$a$ on conflict(profile_id,device_id,day,projeto_id,cliente_id,review_cliente_id,review_empresa_id,context_key) do update set$a$;
 select pg_get_functiondef('private.reconcile_activity_segments(uuid,uuid,date[])'::regprocedure) into def;
 if (length(def)-length(replace(def,alvo,'')))/length(alvo)<>1 then
  raise exception 'on conflict não encontrado exatamente uma vez em reconcile_activity_segments'; end if;
 execute replace(def,alvo,troca);
end
$mig$;

-- ── reconcile_activity_segments_for (reconciliação da revisão) ─────────────
-- Agrupa também por review_cliente_id/review_empresa_id, processa bucket sem
-- projeto mas com destino cliente/empresa, e usa resolve_activity_destination
-- nesse caso. O caminho com projeto segue derivando o cliente do projeto.
do $mig$
declare
 def text; pares text[][]; i int; alvo text; troca text;
begin
 select pg_get_functiondef('private.reconcile_activity_segments_for(uuid,uuid,date[])'::regprocedure) into def;
 pares:=array[
  array[
   $o$ timers tstzmultirange; b public.project_activity_buckets; entry_id uuid; cid uuid;$o$,
   $n$ timers tstzmultirange; b public.project_activity_buckets; entry_id uuid; cid uuid; dest private.activity_destination;$n$],
  array[
   $o$  select coalesce(review_projeto_id,projeto_id) as projeto_id,day,context_key,$o$,
   $n$  select coalesce(review_projeto_id,projeto_id) as projeto_id,review_cliente_id,review_empresa_id,day,context_key,$n$],
  array[
   $o$  from slices group by coalesce(review_projeto_id,projeto_id),day,context_key$o$,
   $n$  from slices group by coalesce(review_projeto_id,projeto_id),review_cliente_id,review_empresa_id,day,context_key$n$],
  array[
   $o$ insert into public.project_activity_buckets(profile_id,device_id,day,projeto_id,context_key,review_label,accounted_seconds)
 select p_profile,p_device,day,projeto_id,context_key,label,seconds from totals$o$,
   $n$ insert into public.project_activity_buckets(profile_id,device_id,day,projeto_id,review_cliente_id,review_empresa_id,context_key,review_label,accounted_seconds)
 select p_profile,p_device,day,projeto_id,review_cliente_id,review_empresa_id,context_key,label,seconds from totals$n$],
  array[
   $o$ on conflict(profile_id,device_id,day,projeto_id,cliente_id,context_key) do update set$o$,
   $n$ on conflict(profile_id,device_id,day,projeto_id,cliente_id,review_cliente_id,review_empresa_id,context_key) do update set$n$],
  array[
   $o$and (projeto_id is not null or apontamento_id is not null) order by id$o$,
   $n$and (projeto_id is not null or review_cliente_id is not null or review_empresa_id is not null or apontamento_id is not null) order by id$n$],
  array[
   $o$  if b.apontamento_id is null then
   select cliente_id into cid from public.projetos where id=b.projeto_id and created_by=p_profile;
   if not found then raise exception 'Projeto sem acesso'; end if;
   insert into public.apontamentos(id,profile_id,cliente_id,projeto_id,data,descricao,horas_gastas,
    modo,status,approval_status,tipo,capture_bucket_id)
   values(entry_id,p_profile,cid,b.projeto_id,b.day,b.review_label,b.accounted_seconds/3600,
    'manual','finalizado','aprovado','projeto',b.id);
  else$o$,
   $n$  if b.apontamento_id is null then
   if b.projeto_id is not null then
    select cliente_id into cid from public.projetos where id=b.projeto_id and created_by=p_profile;
    if not found then raise exception 'Projeto sem acesso'; end if;
    insert into public.apontamentos(id,profile_id,cliente_id,projeto_id,data,descricao,horas_gastas,
     modo,status,approval_status,tipo,capture_bucket_id)
    values(entry_id,p_profile,cid,b.projeto_id,b.day,b.review_label,b.accounted_seconds/3600,
     'manual','finalizado','aprovado','projeto',b.id);
   else
    dest:=private.resolve_activity_destination(null,b.review_cliente_id,b.review_empresa_id);
    insert into public.apontamentos(id,profile_id,cliente_id,empresa_id,projeto_id,data,descricao,horas_gastas,
     modo,status,approval_status,tipo,capture_bucket_id)
    values(entry_id,p_profile,dest.cliente_id,dest.empresa_id,null,b.day,b.review_label,b.accounted_seconds/3600,
     'manual','finalizado','aprovado',dest.tipo,b.id);
   end if;
  else$n$],
  array[
   $o$    and capture_bucket_id=b.id and projeto_id=b.projeto_id and data=b.day and modo='manual'$o$,
   $n$    and capture_bucket_id=b.id and projeto_id is not distinct from b.projeto_id and data=b.day and modo='manual'$n$]
 ];
 for i in 1..array_length(pares,1) loop
  alvo:=pares[i][1]; troca:=pares[i][2];
  if (length(def)-length(replace(def,alvo,'')))/length(alvo)<>1 then
   raise exception 'Trecho % não encontrado exatamente uma vez em reconcile_activity_segments_for', i; end if;
  def:=replace(def,alvo,troca);
 end loop;
 if position('record_edits' in def)=0 then
  raise exception 'O desvio de record_edits se perdeu no remendo'; end if;
 if position('capture_pauses' in def)=0 then
  raise exception 'O desconto das pausas do agente se perdeu no remendo'; end if;
 execute def;
end
$mig$;

-- ── Capacidades do sincronizador ──────────────────────────────────────────
-- can_sync_project_bucket exigia projeto_id — passa a aceitar também um
-- bucket cujo destino seja cliente ou empresa direto (sem projeto).
create or replace function private.can_sync_project_bucket(p_entry uuid,p_bucket uuid) returns boolean
language sql stable security definer set search_path='' as $$
 select auth.uid() is not null and private.current_role() is not null and exists(
  select 1 from private.activity_bucket_sync_context c
  join public.project_activity_buckets b on b.id=c.bucket_id
  where c.transaction_id=txid_current() and c.profile_id=auth.uid()
   and b.profile_id=auth.uid()
   and (b.projeto_id is not null or b.review_cliente_id is not null or b.review_empresa_id is not null)
   and c.apontamento_id=p_entry and b.apontamento_id=p_entry and c.bucket_id=p_bucket)
$$;
revoke all on function private.can_sync_project_bucket(uuid,uuid) from public,anon;
grant execute on function private.can_sync_project_bucket(uuid,uuid) to authenticated;

-- is_device_bucket_sync tinha só o ramo com projeto (join interno em projetos,
-- nunca casa quando b.projeto_id é nulo). Em vez de reescrever a função, o
-- ramo novo é somado ao texto vigente — o ramo de projeto fica byte a byte
-- igual, incluindo o que 20261014183458 ajustou nele.
do $mig$
declare def text; corpo text; novo text;
begin
 select prosrc into corpo from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='private' and p.proname='is_device_bucket_sync';
 if corpo is null then raise exception 'is_device_bucket_sync não encontrada'; end if;
 if position('review_cliente_id' in corpo)>0 then
  raise exception 'is_device_bucket_sync já tem o ramo de cliente/empresa'; end if;
 if position('public.projeto_clientes' in corpo)=0 then
  raise exception 'is_device_bucket_sync não é a versão esperada (sem o ramo de projeto_clientes)'; end if;
 novo:=' select ('||corpo||$b$) or
 exists(select 1 from private.device_capture_write_context d
 join private.activity_bucket_sync_context c on c.transaction_id=d.transaction_id and c.profile_id=d.profile_id
 join public.project_activity_buckets b on b.id=c.bucket_id and b.profile_id=d.profile_id and b.device_id=d.device_id
 where d.transaction_id=txid_current() and c.apontamento_id=(p_new->>'id')::uuid and b.apontamento_id=c.apontamento_id
 and (p_new->>'profile_id')::uuid=d.profile_id and (p_new->>'capture_bucket_id')::uuid=b.id
 and b.projeto_id is null and (b.review_cliente_id is not null or b.review_empresa_id is not null)
 and (p_new->>'projeto_id') is null and (p_new->>'data')::date=b.day
 and p_new->>'descricao'=b.review_label and abs((p_new->>'horas_gastas')::numeric-b.accounted_seconds/3600)<0.00000001
 and p_new->>'modo'='manual' and p_new->>'status'='finalizado' and p_new->>'approval_status'='aprovado'
 and (p_new->>'cliente_id')::uuid is not distinct from b.review_cliente_id
 and (p_new->>'empresa_id')::uuid is not distinct from b.review_empresa_id
 and (p_old is null or (p_new-array['horas_gastas','descricao','updated_at'])=(p_old-array['horas_gastas','descricao','updated_at'])))$b$;
 execute format(
  'create or replace function private.is_device_bucket_sync(p_new jsonb,p_old jsonb) returns boolean language sql stable security definer set search_path to '''' as $fn$%s$fn$',
  novo);
end
$mig$;
revoke all on function private.is_device_bucket_sync(jsonb,jsonb) from public,anon;
grant execute on function private.is_device_bucket_sync(jsonb,jsonb) to authenticated;

-- ── confirm_v2_project_activity ganha cliente/empresa ─────────────────────
-- "create or replace" com parâmetros novos no fim, mesmo com default, registra
-- uma sobrecarga nova em vez de substituir a de 3 argumentos — sem o drop
-- explícito as duas conviveriam e toda chamada de 3 argumentos ficaria ambígua.
drop function if exists public.confirm_v2_project_activity(uuid,uuid,text);
drop function if exists private.confirm_v2_project_activity(uuid,uuid,text);
create or replace function private.confirm_v2_project_activity(
 p_bucket_id uuid,p_projeto_id uuid,p_title text,p_cliente_id uuid default null,p_empresa_id uuid default null
) returns uuid
language plpgsql security definer set search_path='' as $$
declare
 uid uuid:=auth.uid(); b public.project_activity_buckets; clean_title text:=nullif(btrim(p_title),'');
 entry_id uuid; segment_count integer; dest private.activity_destination;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_bucket_id is null or clean_title is null or length(clean_title)>160 then
  raise exception 'Dados de registro inválidos'; end if;
 if (p_projeto_id is not null)::int+(p_cliente_id is not null)::int+(p_empresa_id is not null)::int<>1 then
  raise exception 'Escolha um destino: projeto, cliente ou empresa'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 select * into b from public.project_activity_buckets where id=p_bucket_id and profile_id=uid for update;
 if not found or b.projeto_id is not null or b.review_cliente_id is not null or b.review_empresa_id is not null
    or b.accounted_seconds<=0 then
  raise exception 'Atividade sem tempo pendente'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text||'/'||b.device_id::text,1));
 -- Só para validar acesso e exclusividade do destino; o apontamento em si é
 -- montado depois, dentro de reconcile_activity_segments_for.
 dest:=private.resolve_activity_destination(p_projeto_id,p_cliente_id,p_empresa_id);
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
revoke all on function private.confirm_v2_project_activity(uuid,uuid,text,uuid,uuid) from public,anon,authenticated;
grant execute on function private.confirm_v2_project_activity(uuid,uuid,text,uuid,uuid) to authenticated;
create or replace function public.confirm_v2_project_activity(
 p_bucket_id uuid,p_projeto_id uuid,p_title text,p_cliente_id uuid default null,p_empresa_id uuid default null
) returns uuid
language sql security invoker set search_path='' as $$
 select private.confirm_v2_project_activity(p_bucket_id,p_projeto_id,p_title,p_cliente_id,p_empresa_id)
$$;
revoke all on function public.confirm_v2_project_activity(uuid,uuid,text,uuid,uuid) from public,anon;
grant execute on function public.confirm_v2_project_activity(uuid,uuid,text,uuid,uuid) to authenticated;

-- ── split_v2_pending_activity ─────────────────────────────────────────────
-- Divide tempo pendente da captura V2: separa os primeiros p_seconds segundos
-- (em ordem cronológica) em um registro próprio com destino escolhido,
-- deixando o resto pendente. Diferente da divisão V1 (que só subtrai de um
-- total escalar), aqui o tempo pendente vem de intervalos reais
-- (activity_capture_segments.accounted_intervals) — recortar exige mexer nos
-- intervalos de verdade, não só num número.
create function private.split_v2_pending_activity(
 p_bucket_id uuid,p_seconds numeric,p_title text,
 p_projeto_id uuid default null,p_cliente_id uuid default null,p_empresa_id uuid default null
) returns uuid
language plpgsql security definer set search_path='' as $$
declare
 uid uuid:=auth.uid(); b public.project_activity_buckets; clean_title text:=nullif(btrim(p_title),'');
 entry_id uuid; dest private.activity_destination;
 seg record; remaining numeric; taken_ranges tstzmultirange; remainder_ranges tstzmultirange;
 iv tstzrange; iv_seconds numeric; cut timestamptz; taken_seconds numeric;
begin
 if uid is null or private.current_role() is null then raise exception 'Acesso inativo'; end if;
 if p_bucket_id is null or clean_title is null or length(clean_title)>160
  or p_seconds is null or p_seconds<=0 or p_seconds>='Infinity'::numeric then
  raise exception 'Dados da divisão inválidos'; end if;
 if (p_projeto_id is not null)::int+(p_cliente_id is not null)::int+(p_empresa_id is not null)::int<>1 then
  raise exception 'Escolha um destino: projeto, cliente ou empresa'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text,0));
 select * into b from public.project_activity_buckets where id=p_bucket_id and profile_id=uid for update;
 if not found or b.projeto_id is not null or b.review_cliente_id is not null or b.review_empresa_id is not null
    or b.accounted_seconds<=0 then raise exception 'Atividade sem tempo pendente'; end if;
 if p_seconds>b.accounted_seconds then raise exception 'A divisão não pode ultrapassar o tempo pendente disponível'; end if;
 perform pg_advisory_xact_lock(hashtextextended(uid::text||'/'||b.device_id::text,1));
 dest:=private.resolve_activity_destination(p_projeto_id,p_cliente_id,p_empresa_id);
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
revoke all on function private.split_v2_pending_activity(uuid,numeric,text,uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function private.split_v2_pending_activity(uuid,numeric,text,uuid,uuid,uuid) to authenticated;
create function public.split_v2_pending_activity(
 p_bucket_id uuid,p_seconds numeric,p_title text,
 p_projeto_id uuid default null,p_cliente_id uuid default null,p_empresa_id uuid default null
) returns uuid
language sql security invoker set search_path='' as $$
 select private.split_v2_pending_activity(p_bucket_id,p_seconds,p_title,p_projeto_id,p_cliente_id,p_empresa_id)
$$;
revoke all on function public.split_v2_pending_activity(uuid,numeric,text,uuid,uuid,uuid) from public,anon;
grant execute on function public.split_v2_pending_activity(uuid,numeric,text,uuid,uuid,uuid) to authenticated;

notify pgrst,'reload schema';
