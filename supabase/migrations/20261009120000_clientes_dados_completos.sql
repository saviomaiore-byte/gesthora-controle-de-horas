begin;

alter table public.clientes
 add column cnpj text,
 add column cpf text,
 add column rg text,
 add column endereco text,
 add column telefone text,
 add column estado_civil text,
 add column data_nascimento date,
 add column contrato text constraint cliente_contrato_valido check(contrato is null or contrato in ('PJ','PF'));

-- Um GRANT de tabela inteira (já existente desde a migration original de clientes)
-- não é restringido por um REVOKE de coluna específica — a concessão mais ampla
-- continua valendo para todas as colunas, inclusive as revogadas. Por isso aqui
-- é preciso revogar a tabela inteira primeiro e conceder de volta só as colunas
-- não sensíveis, deixando cpf/rg de fato inacessíveis por select direto.
revoke select on public.clientes from authenticated;
grant select (id,nome,cnpj,endereco,telefone,estado_civil,data_nascimento,contrato,created_at,updated_at,created_by)
 on public.clientes to authenticated;

-- security_invoker=true checaria privilégio de coluna do papel que consulta
-- para toda coluna referenciada no SELECT da view, inclusive dentro do CASE —
-- quebraria a view pra todo mundo por causa do revoke de select em cpf/rg
-- acima. Sem security_invoker, a view roda com o privilégio do dono (que tem
-- acesso total à tabela e ignora a RLS dela), e o filtro de linha e a
-- mascara de coluna abaixo reproduzem manualmente o que a RLS faria. Isso é
-- intencional: o linter de segurança do Supabase vai sinalizar esta view como
-- "security definer view" — é esperado, não um descuido.
-- security_barrier=true garante que um filtro do chamador que não seja
-- "leakproof" só seja avaliado depois do filtro de linha abaixo
-- (private.can_read_client / current_role() is not null) já ter rodado —
-- sem isso, o planner poderia empurrar esse filtro pra antes, avaliando-o
-- contra linhas que a view deveria esconder (ex.: de um usuário inativo) e
-- vazando informação por efeito colateral (erro, tempo de resposta). A
-- máscara de cpf/rg em si não precisa dessa proteção: cpf/rg já são a
-- expressão do CASE, então um filtro empurrado pra baixo só compararia
-- contra o valor já mascarado, nunca contra o valor real.
create or replace view public.vw_clientes_detalhe with(security_barrier=true) as
select
 c.id,c.nome,c.cnpj,c.endereco,c.telefone,c.estado_civil,c.data_nascimento,c.contrato,
 c.created_at,c.updated_at,c.created_by,
 case when (select private.current_role()) in ('admin','manager') then c.cpf else null end as cpf,
 case when (select private.current_role()) in ('admin','manager') then c.rg else null end as rg
from public.clientes c
where (select private.current_role()) is not null and private.can_read_client(c.id);
revoke all on public.vw_clientes_detalhe from public,anon,authenticated;
grant select on public.vw_clientes_detalhe to authenticated;

-- Atenção, manutenção futura: o filtro de linha acima foi copiado à mão da
-- RLS real e mais recente da tabela (política `clients_read`, recriada em
-- 20261002193812_clientes_por_usuario.sql, com `using(private.can_read_client(id))`
-- cujo corpo atual está em 20261007150000_nucleo_obrigacoes_01_catalogo_e_acesso.sql)
-- porque a view roda sem RLS, como dona. Se aquela política mudar sem que
-- este filtro mude junto, a view passa a divergir silenciosamente do que a
-- tabela realmente permite. Da mesma forma, qualquer coluna nova em
-- `clientes` nasce inacessível a `authenticated` até ser explicitamente
-- concedida (grant) acima — e esta view não a mostra até ser adicionada à
-- lista de colunas.

commit;
