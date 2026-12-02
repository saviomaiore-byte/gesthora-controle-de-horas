begin;

create table public.clientes (
 id uuid primary key default gen_random_uuid(),
 nome text not null,
 created_at timestamptz default now(),
 updated_at timestamptz default now(),
 created_by uuid not null default auth.uid() references public.profiles(id)
);

create table public.projetos (
 id uuid primary key default gen_random_uuid(),
 cliente_id uuid not null references public.clientes(id) on delete cascade,
 nome text not null,
 descricao text,
 status text default 'em_andamento',
 data_inicio date,
 data_fim date,
 created_at timestamptz default now(),
 updated_at timestamptz default now(),
 created_by uuid not null default auth.uid() references public.profiles(id),
 visivel_para_todos boolean not null default false
);

create table public.apontamentos (
 id uuid primary key default gen_random_uuid(),
 projeto_id uuid references public.projetos(id) on delete cascade,
 cliente_id uuid references public.clientes(id) on delete cascade,
 descricao text,
 data date not null default current_date,
 modo text not null default 'manual',
 status text not null default 'finalizado',
 hora_inicio timestamptz,
 hora_fim timestamptz,
 horas_gastas numeric(5,2),
 tipo text default 'projeto',
 created_at timestamptz default now(),
 profile_id uuid not null references public.profiles(id),
 constraint chk_modo_ponto_tem_inicio check(modo='manual' or hora_inicio is not null),
 constraint chk_projeto_ou_cliente check(
  projeto_id is not null or cliente_id is not null or
  (tipo='interno' and nullif(btrim(descricao),'') is not null)
 )
);

alter table public.clientes enable row level security;
alter table public.projetos enable row level security;
alter table public.apontamentos enable row level security;

create view public.vw_horas_por_funcionario as
 select pr.id profile_id,pr.full_name funcionario_nome,sum(a.horas_gastas) total_horas
 from public.apontamentos a join public.profiles pr on pr.id=a.profile_id
 where a.status='finalizado' group by pr.id,pr.full_name;
create view public.vw_horas_por_cliente as
 select c.id cliente_id,c.nome cliente_nome,sum(a.horas_gastas) total_horas
 from public.apontamentos a join public.clientes c on c.id=a.cliente_id
 where a.status='finalizado' group by c.id,c.nome;
create view public.vw_horas_por_projeto as
 select p.id projeto_id,p.nome projeto_nome,c.nome cliente_nome,sum(a.horas_gastas) total_horas
 from public.apontamentos a join public.projetos p on p.id=a.projeto_id
 join public.clientes c on c.id=p.cliente_id
 where a.status='finalizado' group by p.id,p.nome,c.nome;

create function public.calcular_horas_apontamento() returns trigger language plpgsql as $$
begin
 if new.modo='ponto' and new.status='finalizado' and new.hora_inicio is not null and new.hora_fim is not null
 then new.horas_gastas:=extract(epoch from(new.hora_fim-new.hora_inicio))/3600.0; end if;
 return new;
end $$;
create trigger trg_calcular_horas before insert or update on public.apontamentos
 for each row execute function public.calcular_horas_apontamento();

create function public.checar_visivel_para_todos() returns trigger language plpgsql as $$
begin new.updated_at:=now();return new;end $$;
create trigger trg_checar_visivel_para_todos before insert or update on public.projetos
 for each row execute function public.checar_visivel_para_todos();

create function public.checar_acesso_apontamento() returns trigger language plpgsql as $$
begin return new;end $$;
create trigger trg_checar_acesso_apontamento before insert or update on public.apontamentos
 for each row execute function public.checar_acesso_apontamento();

create function public.handle_new_profile() returns trigger language plpgsql security definer set search_path='' as $$
begin
 insert into public.profiles(id,full_name) values(new.id,coalesce(nullif(trim(new.raw_user_meta_data->>'nome'),''),'Novo funcionário'))
 on conflict(id) do nothing;
 return new;
end $$;
create trigger on_auth_user_created after insert on auth.users
 for each row execute function public.handle_new_profile();

create function public.rls_auto_enable() returns event_trigger language plpgsql security definer set search_path='pg_catalog' as $$
begin null;end $$;

create unique index idx_apontamento_unico_em_andamento on public.apontamentos(profile_id)
 where status='em_andamento';

commit;
