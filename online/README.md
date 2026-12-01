# SmartStock Online

Piloto separado da demonstração pública e do piloto SQLite. A página usa exclusivamente a chave publicável do projeto pessoal. Não inclua chaves secretas no navegador.

## Primeiro acesso

No Supabase pessoal, em Authentication > Users, crie um usuário administrador com seu próprio e-mail e senha ou use convite. Copie o UUID exato do usuário criado. No SQL Editor execute, substituindo o placeholder pelo UUID confirmado:

```sql
insert into public.perfis(id,nivel_acesso,unidade)
values ('UUID-DO-USUARIO'::uuid,'ROOT','Central');
```

Não promova automaticamente novos usuários. O ROOT poderá associar perfis às demais contas já criadas em Auth usando a tela Administração. Não use o UUID de outra pessoa.

## Escopo

Cadastro e baixa em lote, vínculo/desvínculo de chip, movimentação de insumos com mínimo, transferências unitárias com confirmação/divergência/devolução, consulta e auditoria. A tela mostra até 1000 registros por tabela. Sem integração comercial, agendamento, entregas técnicas, envio de alertas por e-mail ou sincronização com sistemas externos nesta fase. Não é a versão empresarial completa.

Testes SQL transacionais realizados com fixture revertida: cadastro, vínculo, transferência, confirmação, insumos e baixa. O login real e a interface publicada precisam de teste após criação da conta administradora.
