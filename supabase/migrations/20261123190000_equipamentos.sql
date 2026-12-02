-- Equipamentos (23/11/2026): cadastro, situação (estoque/uso/manutenção/baixado),
-- responsável e setor, e histórico de movimentações. Acesso exclusivo de
-- administradores ativos, sempre dentro da própria empresa.
-- Responsável: usuário da empresa (responsavel_id) ou só um nome, para quem
-- não tem login (responsavel_nome). Setor: public.departments.

create or replace function private.empresa_do_admin()
returns uuid language sql stable security definer set search_path to '' as $$
 select empresa_id from public.profiles where id=(select auth.uid()) and active and role='admin'
$$;
revoke all on function private.empresa_do_admin() from public, anon;
grant execute on function private.empresa_do_admin() to authenticated;

create table public.equipamentos(
 id uuid primary key default gen_random_uuid(),
 empresa_id uuid not null references public.empresas(id) on delete cascade,
 nome text not null check (length(btrim(nome)) between 1 and 120),
 tipo text,
 marca_modelo text,
 numero_serie text,
 patrimonio text,
 observacao text,
 status text not null default 'estoque' check (status in ('estoque','uso','manutencao','baixado')),
 responsavel_id uuid references public.profiles(id) on delete set null,
 responsavel_nome text,
 department_id uuid references public.departments(id) on delete set null,
 created_by uuid default auth.uid() references public.profiles(id) on delete set null,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now()
);
create unique index equipamentos_patrimonio_uk on public.equipamentos(empresa_id, lower(btrim(patrimonio)))
 where patrimonio is not null and btrim(patrimonio)<>'';
create index equipamentos_empresa_status_idx on public.equipamentos(empresa_id, status);

create table public.equipamento_movimentacoes(
 id uuid primary key default gen_random_uuid(),
 empresa_id uuid not null references public.empresas(id) on delete cascade,
 equipamento_id uuid not null references public.equipamentos(id) on delete cascade,
 tipo text not null check (tipo in ('entrada','entrega','devolucao','transferencia','manutencao','retorno','baixa')),
 status_anterior text,
 status_novo text not null,
 de_responsavel_id uuid references public.profiles(id) on delete set null,
 de_responsavel_nome text,
 de_department_id uuid references public.departments(id) on delete set null,
 para_responsavel_id uuid references public.profiles(id) on delete set null,
 para_responsavel_nome text,
 para_department_id uuid references public.departments(id) on delete set null,
 observacao text,
 data timestamptz not null default now(),
 created_by uuid default auth.uid() references public.profiles(id) on delete set null,
 created_at timestamptz not null default now()
);
create index equipamento_mov_empresa_data_idx on public.equipamento_movimentacoes(empresa_id, data desc);
create index equipamento_mov_equip_data_idx on public.equipamento_movimentacoes(equipamento_id, data desc);

alter table public.equipamentos enable row level security;
alter table public.equipamento_movimentacoes enable row level security;

create policy equipamentos_admin on public.equipamentos for all to authenticated
 using (empresa_id = (select private.empresa_do_admin()))
 with check (empresa_id = (select private.empresa_do_admin()));
-- Histórico imutável: só leitura e inserção.
create policy equipamento_mov_admin_read on public.equipamento_movimentacoes for select to authenticated
 using (empresa_id = (select private.empresa_do_admin()));
create policy equipamento_mov_admin_insert on public.equipamento_movimentacoes for insert to authenticated
 with check (empresa_id = (select private.empresa_do_admin()));

revoke all on public.equipamentos, public.equipamento_movimentacoes from anon;
revoke all on public.equipamentos, public.equipamento_movimentacoes from authenticated;
grant select, insert, update, delete on public.equipamentos to authenticated;
grant select, insert on public.equipamento_movimentacoes to authenticated;

-- Cadastro: cria o equipamento em estoque e registra a entrada.
create or replace function public.cadastrar_equipamento(
 p_nome text, p_tipo text default null, p_marca_modelo text default null,
 p_numero_serie text default null, p_patrimonio text default null, p_observacao text default null)
returns uuid language plpgsql security invoker set search_path to '' as $$
declare eid uuid := private.empresa_do_admin(); novo uuid;
begin
 if eid is null then raise exception 'Somente administradores podem cadastrar equipamentos'; end if;
 if coalesce(btrim(p_nome),'')='' then raise exception 'Informe o nome do equipamento'; end if;
 insert into public.equipamentos(empresa_id,nome,tipo,marca_modelo,numero_serie,patrimonio,observacao)
 values(eid,btrim(p_nome),nullif(btrim(p_tipo),''),nullif(btrim(p_marca_modelo),''),nullif(btrim(p_numero_serie),''),
  nullif(btrim(p_patrimonio),''),nullif(btrim(p_observacao),''))
 returning id into novo;
 insert into public.equipamento_movimentacoes(empresa_id,equipamento_id,tipo,status_anterior,status_novo,observacao)
 values(eid,novo,'entrada',null,'estoque','Cadastro do equipamento');
 return novo;
end $$;

-- Movimentação: valida a transição, grava o histórico (de → para) e atualiza o equipamento.
--  entrega:       estoque → uso (exige responsável)
--  transferencia: uso → uso (exige responsável)
--  devolucao:     uso → estoque
--  manutencao:    estoque|uso → manutencao
--  retorno:       manutencao → estoque
--  baixa:         estoque|manutencao → baixado
create or replace function public.movimentar_equipamento(
 p_equipamento_id uuid, p_tipo text,
 p_responsavel_id uuid default null, p_responsavel_nome text default null,
 p_department_id uuid default null, p_observacao text default null, p_data timestamptz default null)
returns void language plpgsql security invoker set search_path to '' as $$
declare
 eid uuid := private.empresa_do_admin();
 e public.equipamentos%rowtype;
 novo_status text; resp_id uuid; resp_nome text; dept uuid;
begin
 if eid is null then raise exception 'Somente administradores podem movimentar equipamentos'; end if;
 select * into e from public.equipamentos where id=p_equipamento_id and empresa_id=eid for update;
 if not found then raise exception 'Equipamento não encontrado'; end if;

 if p_tipo='entrega' and e.status='estoque' then novo_status:='uso';
 elsif p_tipo='transferencia' and e.status='uso' then novo_status:='uso';
 elsif p_tipo='devolucao' and e.status='uso' then novo_status:='estoque';
 elsif p_tipo='manutencao' and e.status in ('estoque','uso') then novo_status:='manutencao';
 elsif p_tipo='retorno' and e.status='manutencao' then novo_status:='estoque';
 elsif p_tipo='baixa' and e.status in ('estoque','manutencao') then novo_status:='baixado';
 else raise exception 'Movimentação "%" não é possível com o equipamento em "%"', p_tipo, e.status;
 end if;

 if novo_status='uso' then
  if p_responsavel_id is not null then
   select full_name, coalesce(p_department_id, department_id) into resp_nome, dept
    from public.profiles where id=p_responsavel_id and empresa_id=eid and active;
   if not found then raise exception 'Responsável não encontrado nesta empresa'; end if;
   resp_id := p_responsavel_id;
  else
   resp_nome := nullif(btrim(p_responsavel_nome),'');
   if resp_nome is null then raise exception 'Informe o responsável'; end if;
   dept := p_department_id;
  end if;
 end if;

 insert into public.equipamento_movimentacoes(empresa_id,equipamento_id,tipo,status_anterior,status_novo,
  de_responsavel_id,de_responsavel_nome,de_department_id,para_responsavel_id,para_responsavel_nome,para_department_id,observacao,data)
 values(eid,e.id,p_tipo,e.status,novo_status,e.responsavel_id,e.responsavel_nome,e.department_id,resp_id,resp_nome,dept,
  nullif(btrim(p_observacao),''),coalesce(p_data,now()));

 update public.equipamentos set status=novo_status,responsavel_id=resp_id,responsavel_nome=resp_nome,department_id=dept,updated_at=now()
  where id=e.id;
end $$;

revoke all on function public.cadastrar_equipamento(text,text,text,text,text,text) from public, anon;
revoke all on function public.movimentar_equipamento(uuid,text,uuid,text,uuid,text,timestamptz) from public, anon;
grant execute on function public.cadastrar_equipamento(text,text,text,text,text,text) to authenticated;
grant execute on function public.movimentar_equipamento(uuid,text,uuid,text,uuid,text,timestamptz) to authenticated;
