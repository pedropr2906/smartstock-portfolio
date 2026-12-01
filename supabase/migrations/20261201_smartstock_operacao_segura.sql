
ALTER TABLE public.insumos ADD COLUMN estoque_minimo integer NOT NULL DEFAULT 5 CHECK (estoque_minimo>=0);
CREATE UNIQUE INDEX ss_insumo_nome ON public.insumos(unidade_id,lower(btrim(descricao)));
CREATE UNIQUE INDEX ss_vinculo_r ON public.associacoes(rastreador_id) WHERE status IN ('PLANEJADA','CONFIRMADA');
CREATE UNIQUE INDEX ss_vinculo_c ON public.associacoes(chip_id) WHERE status IN ('PLANEJADA','CONFIRMADA');
CREATE FUNCTION public.meu_nivel_acesso() RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$ SELECT nivel_acesso FROM public.perfis WHERE id=auth.uid() AND ativo $$;
CREATE FUNCTION public.ss_pode_unidade(p_unidade bigint,p_escrita boolean DEFAULT false) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$ SELECT EXISTS(SELECT 1 FROM public.perfis p JOIN public.unidades u ON u.id=p_unidade AND u.ativa WHERE p.id=auth.uid() AND p.ativo AND (p.nivel_acesso='ROOT' OR p.unidade=u.nome) AND (NOT p_escrita OR p.nivel_acesso IN ('ROOT','GESTOR'))) $$;
CREATE FUNCTION public.ss_auditar() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$ BEGIN INSERT INTO public.auditoria_estoque(tabela,registro_id,operacao,dados_anteriores,dados_novos,responsavel_id,justificativa) VALUES(TG_TABLE_NAME,coalesce(to_jsonb(NEW)->>'id',to_jsonb(OLD)->>'id'),TG_OP,CASE WHEN TG_OP<>'INSERT' THEN to_jsonb(OLD) END,CASE WHEN TG_OP<>'DELETE' THEN to_jsonb(NEW) END,auth.uid(),nullif(current_setting('app.justificativa_auditoria',true),'')); IF TG_OP='DELETE' THEN RETURN OLD; END IF; RETURN NEW; END; $$;
CREATE FUNCTION public.ss_unidade_criar(p_nome text) RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$ DECLARE v bigint; BEGIN IF public.meu_nivel_acesso() IS DISTINCT FROM 'ROOT' OR coalesce(length(btrim(p_nome)),0) NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Sem autorização ou nome inválido'; END IF; INSERT INTO public.unidades(nome) VALUES(btrim(p_nome)) RETURNING id INTO v; RETURN v; END; $$;
CREATE FUNCTION public.ss_ativos_lote(p_lote uuid,p_unidade bigint,p_material text,p_operacao text,p_itens jsonb,p_motivo text DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE x jsonb; codigo text; tabela text; campo text; reg bigint; situ text; unidade bigint; resultado jsonb:='[]'; anterior public.lotes_estoque%rowtype;
BEGIN
IF NOT public.ss_pode_unidade(p_unidade,true) OR p_lote IS NULL OR p_material IS NULL OR p_material NOT IN ('RASTREADOR','CHIP','TAG') OR p_operacao IS NULL OR p_operacao NOT IN ('CADASTRO','BAIXA') OR jsonb_typeof(p_itens) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Operação inválida ou não autorizada'; END IF;
IF jsonb_array_length(p_itens) NOT BETWEEN 1 AND 100 OR (p_operacao='BAIXA' AND coalesce(length(btrim(p_motivo)),0) NOT BETWEEN 8 AND 500) THEN RAISE EXCEPTION 'Confira lote e justificativa'; END IF;
PERFORM pg_advisory_xact_lock(hashtextextended(p_lote::text,0));
SELECT * INTO anterior FROM public.lotes_estoque WHERE id=p_lote;
IF FOUND THEN IF anterior.responsavel=auth.uid() AND anterior.operacao=p_operacao AND anterior.material=p_material AND anterior.itens=jsonb_build_object('unidade',p_unidade,'itens',p_itens) AND anterior.motivo IS NOT DISTINCT FROM p_motivo THEN RETURN anterior.resultado; END IF; RAISE EXCEPTION 'Identificador de lote em uso'; END IF;
tabela:=CASE p_material WHEN 'RASTREADOR' THEN 'rastreadores' WHEN 'CHIP' THEN 'chips' ELSE 'tags' END; campo:=CASE p_material WHEN 'RASTREADOR' THEN 'imei' WHEN 'CHIP' THEN 'iccid' ELSE 'identificador' END;
PERFORM set_config('app.justificativa_auditoria',coalesce(p_motivo,'Cadastro em lote'),true);
FOR x IN SELECT value FROM jsonb_array_elements(p_itens) ORDER BY value->>'id' LOOP
codigo:=btrim(x->>'id'); IF codigo IS NULL OR codigo !~ (CASE WHEN p_material='CHIP' THEN '^[0-9]{19,22}$' ELSE '^[0-9]{15}$' END) THEN RAISE EXCEPTION 'Identificador inválido'; END IF;
IF p_operacao='CADASTRO' THEN
IF p_material='RASTREADOR' THEN IF coalesce(length(btrim(x->>'modelo')),0) NOT BETWEEN 1 AND 80 THEN RAISE EXCEPTION 'Modelo obrigatório'; END IF; INSERT INTO public.rastreadores(imei,modelo,unidade_id) VALUES(codigo,btrim(x->>'modelo'),p_unidade);
ELSIF p_material='CHIP' THEN INSERT INTO public.chips(iccid,numero,operadora,unidade_id) VALUES(codigo,nullif(btrim(x->>'numero'),''),nullif(btrim(x->>'operadora'),''),p_unidade);
ELSE INSERT INTO public.tags(identificador,unidade_id,criado_por) VALUES(codigo,p_unidade,auth.uid()); END IF;
ELSE EXECUTE format('SELECT id,situacao,unidade_id FROM public.%I WHERE %I=$1 FOR UPDATE',tabela,campo) INTO reg,situ,unidade USING codigo;
IF reg IS NULL OR unidade IS DISTINCT FROM p_unidade OR situ NOT IN ('DISPONIVEL','PRONTO','AGUARDANDO_VERIFICACAO','MANUTENCAO','BLOQUEADO') OR EXISTS(SELECT 1 FROM public.associacoes WHERE status IN ('PLANEJADA','CONFIRMADA') AND ((p_material='RASTREADOR' AND rastreador_id=reg) OR (p_material='CHIP' AND chip_id=reg))) OR EXISTS(SELECT 1 FROM public.itens_entrega_tecnicos i JOIN public.entregas_tecnicos e ON e.id=i.entrega_id WHERE e.status='PENDENTE' AND i.identificador=codigo AND i.tipo_material=p_material) THEN RAISE EXCEPTION 'Item indisponível para baixa: %',codigo; END IF;
EXECUTE format('UPDATE public.%I SET situacao=$1 WHERE id=$2',tabela) USING 'BAIXADO',reg; END IF;
INSERT INTO public.movimentacoes(tipo,material,identificador,unidade_origem_id,responsavel_id,justificativa) VALUES(p_operacao,p_material,codigo,p_unidade,auth.uid(),p_motivo);
resultado:=resultado||jsonb_build_array(jsonb_build_object('id',codigo,'operacao',p_operacao)); END LOOP;
INSERT INTO public.lotes_estoque(id,responsavel,operacao,material,motivo,itens,resultado) VALUES(p_lote,auth.uid(),p_operacao,p_material,p_motivo,jsonb_build_object('unidade',p_unidade,'itens',p_itens),resultado); RETURN resultado;
END; $$;
CREATE FUNCTION public.ss_insumo_movimentar(p_unidade bigint,p_material text,p_quantidade integer,p_minimo integer DEFAULT 5) RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$ DECLARE v integer; BEGIN
IF NOT public.ss_pode_unidade(p_unidade,true) OR coalesce(length(btrim(p_material)),0) NOT BETWEEN 1 AND 120 OR p_quantidade IS NULL OR p_quantidade=0 OR p_minimo IS NULL OR p_minimo<0 THEN RAISE EXCEPTION 'Operação inválida'; END IF;
IF p_quantidade>0 THEN INSERT INTO public.insumos AS i(unidade_id,descricao,quantidade,estoque_minimo) VALUES(p_unidade,btrim(p_material),p_quantidade,p_minimo) ON CONFLICT(unidade_id,lower(btrim(descricao))) DO UPDATE SET quantidade=i.quantidade+excluded.quantidade,estoque_minimo=excluded.estoque_minimo RETURNING quantidade INTO v;
ELSE UPDATE public.insumos SET quantidade=quantidade+p_quantidade WHERE unidade_id=p_unidade AND lower(btrim(descricao))=lower(btrim(p_material)) AND quantidade-quantidade_reservada>= -p_quantidade RETURNING quantidade INTO v; IF NOT FOUND THEN RAISE EXCEPTION 'Saldo insuficiente'; END IF; END IF;
INSERT INTO public.movimentacoes(tipo,material,identificador,quantidade,unidade_origem_id,responsavel_id) VALUES(CASE WHEN p_quantidade>0 THEN 'ENTRADA' ELSE 'SAIDA' END,'INSUMO',p_material,abs(p_quantidade),p_unidade,auth.uid()); RETURN v; END; $$;
CREATE FUNCTION public.ss_vinculo(p_imei text,p_iccid text,p_motivo text,p_desvincular boolean DEFAULT false) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$ DECLARE r public.rastreadores%rowtype; c public.chips%rowtype; BEGIN
SELECT * INTO STRICT r FROM public.rastreadores WHERE imei=p_imei FOR UPDATE; SELECT * INTO STRICT c FROM public.chips WHERE iccid=p_iccid FOR UPDATE;
IF NOT public.ss_pode_unidade(r.unidade_id,true) OR r.unidade_id IS DISTINCT FROM c.unidade_id OR r.situacao NOT IN ('DISPONIVEL','MANUTENCAO') OR coalesce(length(btrim(p_motivo)),0) NOT BETWEEN 3 AND 500 THEN RAISE EXCEPTION 'Vínculo não autorizado'; END IF;
PERFORM set_config('app.justificativa_auditoria',p_motivo,true);
IF p_desvincular THEN UPDATE public.associacoes SET status='CANCELADA' WHERE rastreador_id=r.id AND chip_id=c.id AND status IN ('PLANEJADA','CONFIRMADA'); IF NOT FOUND OR c.situacao<>'RESERVADO' THEN RAISE EXCEPTION 'Vínculo indisponível'; END IF; UPDATE public.chips SET situacao='DISPONIVEL' WHERE id=c.id;
ELSE IF c.situacao<>'DISPONIVEL' THEN RAISE EXCEPTION 'Chip indisponível'; END IF; INSERT INTO public.associacoes(rastreador_id,chip_id,status) VALUES(r.id,c.id,'CONFIRMADA'); UPDATE public.chips SET situacao='RESERVADO' WHERE id=c.id; END IF;
INSERT INTO public.movimentacoes(tipo,material,identificador,unidade_origem_id,responsavel_id,justificativa) VALUES(CASE WHEN p_desvincular THEN 'DESVINCULO' ELSE 'VINCULO' END,'CHIP',p_iccid,r.unidade_id,auth.uid(),p_motivo); END; $$;
CREATE POLICY ss_perfil_proprio ON public.perfis FOR SELECT TO authenticated USING (id=auth.uid() OR public.meu_nivel_acesso()='ROOT');
GRANT SELECT ON public.perfis TO authenticated;
CREATE POLICY ss_unidades_leitura ON public.unidades FOR SELECT TO authenticated USING (public.meu_nivel_acesso() IS NOT NULL);
GRANT SELECT ON public.unidades TO authenticated;
CREATE POLICY ss_leitura ON public.rastreadores FOR SELECT TO authenticated USING(public.ss_pode_unidade(unidade_id,false)); GRANT SELECT ON public.rastreadores TO authenticated;
CREATE POLICY ss_leitura ON public.chips FOR SELECT TO authenticated USING(public.ss_pode_unidade(unidade_id,false)); GRANT SELECT ON public.chips TO authenticated;
CREATE POLICY ss_leitura ON public.tags FOR SELECT TO authenticated USING(public.ss_pode_unidade(unidade_id,false)); GRANT SELECT ON public.tags TO authenticated;
CREATE POLICY ss_leitura ON public.insumos FOR SELECT TO authenticated USING(public.ss_pode_unidade(unidade_id,false)); GRANT SELECT ON public.insumos TO authenticated;
CREATE POLICY ss_leitura ON public.tecnicos FOR SELECT TO authenticated USING(public.ss_pode_unidade(unidade_id,false)); GRANT SELECT ON public.tecnicos TO authenticated;
CREATE POLICY ss_associacoes_leitura ON public.associacoes FOR SELECT TO authenticated USING(EXISTS(SELECT 1 FROM public.rastreadores r WHERE r.id=rastreador_id)); GRANT SELECT ON public.associacoes TO authenticated;
CREATE POLICY ss_movimentos_leitura ON public.movimentacoes FOR SELECT TO authenticated USING(public.ss_pode_unidade(unidade_origem_id,false) OR public.ss_pode_unidade(unidade_destino_id,false)); GRANT SELECT ON public.movimentacoes TO authenticated;
CREATE POLICY ss_auditoria_leitura ON public.auditoria_estoque FOR SELECT TO authenticated USING(public.meu_nivel_acesso()='ROOT'); GRANT SELECT ON public.auditoria_estoque TO authenticated;
CREATE POLICY ss_lote_leitura ON public.lotes_estoque FOR SELECT TO authenticated USING(responsavel=auth.uid() OR public.meu_nivel_acesso()='ROOT'); GRANT SELECT ON public.lotes_estoque TO authenticated;
CREATE TRIGGER ss_auditoria AFTER INSERT OR UPDATE OR DELETE ON public.unidades FOR EACH ROW EXECUTE FUNCTION public.ss_auditar();
CREATE TRIGGER ss_auditoria AFTER INSERT OR UPDATE OR DELETE ON public.rastreadores FOR EACH ROW EXECUTE FUNCTION public.ss_auditar();
CREATE TRIGGER ss_auditoria AFTER INSERT OR UPDATE OR DELETE ON public.chips FOR EACH ROW EXECUTE FUNCTION public.ss_auditar();
CREATE TRIGGER ss_auditoria AFTER INSERT OR UPDATE OR DELETE ON public.tags FOR EACH ROW EXECUTE FUNCTION public.ss_auditar();
CREATE TRIGGER ss_auditoria AFTER INSERT OR UPDATE OR DELETE ON public.insumos FOR EACH ROW EXECUTE FUNCTION public.ss_auditar();
CREATE TRIGGER ss_auditoria AFTER INSERT OR UPDATE OR DELETE ON public.associacoes FOR EACH ROW EXECUTE FUNCTION public.ss_auditar();
CREATE TRIGGER ss_auditoria AFTER INSERT OR UPDATE OR DELETE ON public.movimentacoes FOR EACH ROW EXECUTE FUNCTION public.ss_auditar();
CREATE TRIGGER ss_auditoria AFTER INSERT OR UPDATE OR DELETE ON public.tecnicos FOR EACH ROW EXECUTE FUNCTION public.ss_auditar();
CREATE TRIGGER ss_auditoria AFTER INSERT OR UPDATE OR DELETE ON public.transferencias_unidades FOR EACH ROW EXECUTE FUNCTION public.ss_auditar();
CREATE TRIGGER ss_auditoria AFTER INSERT OR UPDATE OR DELETE ON public.transferencia_itens FOR EACH ROW EXECUTE FUNCTION public.ss_auditar();
CREATE TRIGGER ss_auditoria AFTER INSERT OR UPDATE OR DELETE ON public.entregas_tecnicos FOR EACH ROW EXECUTE FUNCTION public.ss_auditar();
CREATE TRIGGER ss_auditoria AFTER INSERT OR UPDATE OR DELETE ON public.itens_entrega_tecnicos FOR EACH ROW EXECUTE FUNCTION public.ss_auditar();
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.meu_nivel_acesso() TO authenticated;
GRANT EXECUTE ON FUNCTION public.ss_pode_unidade(bigint,boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.ss_unidade_criar(text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.ss_ativos_lote(uuid,bigint,text,text,jsonb,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.ss_insumo_movimentar(bigint,text,integer,integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.ss_vinculo(text,text,text,boolean) TO authenticated;
INSERT INTO public.unidades(nome) VALUES('Central'),('Filial demonstração');
