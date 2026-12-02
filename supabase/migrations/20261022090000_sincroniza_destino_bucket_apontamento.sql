begin;

-- Reclassificar o destino (projeto/cliente/empresa) de um apontamento vindo da
-- captura V2 sem atualizar o bucket que o originou deixa
-- reconcile_activity_segments_for inconsistente: a próxima reconciliação do
-- dia encontra o bucket com o destino antigo apontando pra um apontamento com
-- destino novo, e aborta pra todo o dia com "Identidade do apontamento diverge
-- do bucket" — travando a confirmação de QUALQUER atividade pendente daquele
-- dia, não só a reclassificada. Mantém os dois em sincronia automaticamente,
-- não importa o caminho usado pra editar (update direto, editar_registro_completo
-- ou editar_atividade_confirmada).
create function private.sincroniza_destino_bucket_apontamento() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
 if new.capture_bucket_id is null then return new; end if;
 if new.projeto_id is not distinct from old.projeto_id
   and new.cliente_id is not distinct from old.cliente_id
   and new.empresa_id is not distinct from old.empresa_id then
  return new;
 end if;
 begin
  update public.project_activity_buckets set
   projeto_id=new.projeto_id,review_cliente_id=new.cliente_id,review_empresa_id=new.empresa_id,
   updated_at=now()
  where id=new.capture_bucket_id and profile_id=new.profile_id;
 exception when unique_violation then
  -- Já existe outro bucket do mesmo dia/contexto com esse destino exato; não
  -- há como ter dois buckets na mesma chave. Deixa o apontamento salvar —
  -- a reconciliação seguinte resolve quando esse outro bucket for processado.
  null;
 end;
 return new;
end $$;
revoke all on function private.sincroniza_destino_bucket_apontamento() from public,anon,authenticated;

create trigger trg_sincroniza_destino_bucket after update on public.apontamentos
 for each row execute function private.sincroniza_destino_bucket_apontamento();

commit;
