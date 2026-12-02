begin;

-- Sessão sem cliente (null) continua sendo hora geral do projeto, como hoje.
alter table public.project_capture_scope_sessions add column cliente_id uuid references public.clientes(id);
alter table public.activity_capture_segments add column cliente_id uuid references public.clientes(id);
alter table public.activity_capture_segments add constraint segmento_cliente_exige_projeto
 check(cliente_id is null or projeto_id is not null);
alter table public.project_activity_buckets add column cliente_id uuid references public.clientes(id);

-- O nome da constraint única original foi gerado pelo Postgres (não foi
-- nomeada na criação da tabela); buscar pelo catálogo evita depender do
-- nome exato, que pode variar entre ambientes. A tabela já tem outra
-- constraint 'u' (apontamento_id unique, de 20261005185152) que não pode
-- ser confundida com esta: o filtro compara o conjunto exato de colunas,
-- e "into strict" falha alto se a correspondência não for única.
do $$
declare nome text;
begin
 select con.conname into strict nome
 from pg_constraint con
 where con.conrelid='public.project_activity_buckets'::regclass and con.contype='u'
  and (select array_agg(attname::text order by attname) from pg_attribute
       where attrelid=con.conrelid and attnum=any(con.conkey))
      = (select array_agg(col order by col) from unnest(array['profile_id','device_id','day','projeto_id','context_key']) col);
 execute format('alter table public.project_activity_buckets drop constraint %I',nome);
end $$;
alter table public.project_activity_buckets add constraint project_activity_buckets_unique_slot
 unique nulls not distinct(profile_id,device_id,day,projeto_id,cliente_id,context_key);

create index idx_segments_client on public.activity_capture_segments(cliente_id) where cliente_id is not null;
create index idx_capture_scope_client on public.project_capture_scope_sessions(cliente_id) where cliente_id is not null;

-- Defesa em profundidade: mesmo que algum caminho futuro grave essa sessão
-- fora de ingest_activity_segments_v2, o vínculo projeto/cliente é obrigatório.
create function private.checar_scope_session_cliente() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 -- "before insert" dispara mesmo quando o INSERT é só o lado de tentativa de
 -- um "on conflict(id) do update" (resync de uma sessão já aceita antes): sem
 -- esta exceção, reenviar o mesmo dia depois de remover o vínculo do cliente
 -- travaria o resync, repetindo em definição o mesmo problema corrigido em
 -- ingest_activity_segments_v2 (histórico já aceito precisa continuar aceito,
 -- mesmo que o vínculo atual em projeto_clientes tenha sido removido depois).
 if new.cliente_id is not null
    and not exists(select 1 from public.project_capture_scope_sessions s
     where s.id=new.id and s.profile_id=new.profile_id and s.device_id=new.device_id
      and s.projeto_id=new.projeto_id and s.cliente_id=new.cliente_id)
    and not exists(
      select 1 from public.projeto_clientes where projeto_id=new.projeto_id and cliente_id=new.cliente_id) then
  raise exception 'Cliente não vinculado a este projeto';
 end if;
 return new;
end $$;
revoke all on function private.checar_scope_session_cliente() from public,anon,authenticated;
create trigger trg_scope_session_cliente before insert or update of cliente_id
 on public.project_capture_scope_sessions
 for each row execute function private.checar_scope_session_cliente();

-- Shim temporário: a constraint única acima agora tem 6 colunas, então o
-- "on conflict" desta função (definida em 20261005185152) precisa incluir
-- cliente_id para continuar encontrando o índice de arbitragem. Nada mais
-- muda aqui — a lista de SELECT/INSERT ainda não lê/grava cliente_id, então
-- toda linha continua com cliente_id=NULL (unique nulls not distinct trata
-- NULL=NULL como antes), preservando o comportamento atual byte a byte. A
-- Task 4 deste plano substitui esta função por inteiro, tornando-a
-- cliente_id-aware; este shim existe só para não quebrar o caminho de
-- captura automática enquanto isso não acontece.
create or replace function private.reconcile_activity_segments(p_profile uuid,p_device uuid,p_days date[]) returns void
language plpgsql security definer set search_path='' as $$
declare
 timers tstzmultirange; b public.project_activity_buckets; entry_id uuid; cid uuid;
begin
 if p_profile is distinct from auth.uid() or private.current_role() is null then raise exception 'Acesso inativo'; end if;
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
  select projeto_id,day,context_key,
   (array_agg(context_label order by evidence_captured_at desc,segment_id))[1] as label,
   sum(coalesce((select sum(extract(epoch from(upper(r)-lower(r))))
    from unnest(accounted_intervals*tstzmultirange(day_range)) r),0)) as seconds
  from slices group by projeto_id,day,context_key
 )
 insert into public.project_activity_buckets(profile_id,device_id,day,projeto_id,context_key,review_label,accounted_seconds)
 select p_profile,p_device,day,projeto_id,context_key,label,seconds from totals
 on conflict(profile_id,device_id,day,projeto_id,cliente_id,context_key) do update set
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
end $$;

commit;
