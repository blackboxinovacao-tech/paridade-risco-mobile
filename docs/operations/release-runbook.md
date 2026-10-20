# Runbook de release, smoke e rollback — Paridade Risco

Este runbook é o procedimento operacional da promoção controlada do `master`. Ele não contém credenciais, cookies ou dados pessoais. O responsável pelo release é o `@devops`; o `@qa` aprova as evidências antes do merge.

## 1. Pré-condições e critérios de abortar

Antes de abrir o PR:

1. Confirmar que a story está `Ready for Review` ou `Done`, a branch parte do `origin/master` atualizado e não há mudanças não relacionadas no commit.
2. Executar `npm ci`, `npm run lint`, `npm run typecheck`, `npm test` e `npm run build:api`.
3. Executar `npm run e2e:gate`; o runner usa Compose efêmero, mock Pluggy e limpeza idempotente.
4. Abortar se qualquer gate falhar, houver migração não revisada, healthcheck não responder ou logs exibirem segredos.

O merge só ocorre com os checks obrigatórios do PR verdes. O workflow `release-images.yml` só publica um commit cujo `ci.yml` passou.

Para o contrato específico de webhook, fallback e runtime Pluggy, consultar [`docs/operations/pluggy-sync-runtime.md`](./pluggy-sync-runtime.md).

## 2. Promoção controlada

1. Criar branch `codex/<epic>-<story>`, implementar e registrar a File List na story.
2. Abrir PR contra `master` com resumo, riscos, migrações, evidências e plano de rollback.
3. Aguardar `Chromium smoke + critical flows`, CodeRabbit e os gates de qualidade.
4. Fazer merge pelo PR. O merge **não** faz deploy: o push em `master` só roda o CI.
5. Para publicar, abrir Actions → **Release images** → *Run workflow* na `master` (de preferência fora do horário do worker de preços, seg–sex 10h–17h30 BRT). O workflow constrói as imagens arm64 fora do servidor e aciona, via chave SSH restrita (`deploy-gate.sh`), o `deploy.sh` da Hetzner: backup `pg_dump` validado, migration em container separado, recriação com health check, smoke público e rollback automático se algo falhar. Procedimento, rollback manual e layout do servidor em [`deploy/hetzner/README.md`](../../deploy/hetzner/README.md). Não usar `--force`, `reset --hard` ou alteração destrutiva de volume.

### 2.1. Gate de topologia e divergência

Desde 2026-10-20 a fonte de verdade da topologia é `deploy/hetzner/compose.yml`, instalado em `/opt/paridade-risco-mobile/compose.yml` (o antigo `docker-compose.yml` do servidor ficou só como backup). `apps/api/docker-compose.hetzner.yml` é legado e não é usado pelo deploy. Mesmo assim, o runtime deve ser conferido antes e depois do deploy.

O release deve ser abortado se a topologia efetiva não contiver `app`, `price-scheduler`, `pluggy-scheduler`, `pluggy-webhook-worker` e `telegram-bot`. A presença no YAML não basta: `docker ps`, `docker inspect`, logs de inicialização e ausência de restart loop são evidências obrigatórias.

**Estado reconciliado em 2026-09-15:** o cron carregado em produção, o código, o manifesto versionado, os testes e a documentação usam `*/8 10-16 * * 1-5`. Como o runtime já operava nessa cadência, a reconciliação não exigiu restart do `price-scheduler`. Os novos valores de projeção nos logs (`11088`/`12600`/`2400`) passam a ser exigidos a partir do primeiro deploy da versão reconciliada.

## 3. Smoke pós-deploy

Registrar data, SHA, IDs dos workflows e resultado, sem copiar headers ou payloads:

| Verificação | Evidência esperada | Abortamento |
|---|---|---|
| Health | `GET /api/health` retorna `200` e `ok=true` | qualquer erro ou resposta não-JSON |
| Autenticação | login autenticado e sessão válida no E2E | cookie/token exposto ou login quebrado |
| Resumo/cesta | resumo, cesta ativa e perfil carregam | erro 5xx ou cesta inconsistente |
| Cotações | ativos retornam os 9 tickers canônicos | ticker fora da lista ou preço indisponível sem aviso |
| Scheduler | logs mostram `*/8 10-16`, captura `30 17`, timezone `America/Sao_Paulo`, `planned22=11088`, `planned25=12600`, `margin25=2400` | cadência diferente, retries não contabilizados ou margem negativa |
| Pluggy | conexão, projeção/saúde e frescor carregam; webhook acionável e fallback aparecem nos logs; `pluggy_sync_runs` tem sucesso recente | apenas evento `connector/status_updated`, estado stale sem aviso, serviço ausente, duplicação ou segredo em log |
| CRUD manual | POST/PUT/DELETE de transação retornam `410` e `MANUAL_TRANSACTIONS_DISABLED`; GET técnico continua disponível | qualquer mutação aceita |
| Serviços | runtime contém `app`, `price-scheduler`, `pluggy-scheduler`, `pluggy-webhook-worker` e `telegram-bot`, sem restart loop; MCP saudável | serviço obrigatório ausente, reiniciando ou com healthcheck falho |

Para o smoke determinístico, executar `npm run e2e:gate`. Para inspeção local, usar `docker compose ps`, `docker compose logs --since=10m price-scheduler pluggy-scheduler pluggy-webhook-worker api` e remover/ocultar qualquer valor sensível antes de anexar a evidência.

## 4. Quota e capacidade

O orçamento mensal de cotações é 15.000 chamadas. A configuração aprovada usa 9 ETFs, intervalo de 8 minutos, 55 ciclos intradiários efetivos até 16:55 e uma captura final diária:

- 11.088 chamadas estimadas em 22 pregões;
- 12.600 chamadas estimadas em 25 pregões;
- margem máxima planejada: 2.400 chamadas, antes de retries.

O log do `price-scheduler` deve ser conferido a cada release. Para até 20 conexões Pluggy, confirmar que o fallback mantém skip por item fresco, coalescência/lock e contadores de `planned`, `executed`, `skipped`, `succeeded` e `failed`. Quota próxima, sync duplicado ou crescimento de stale exige abortar a promoção e abrir incidente.

### Eventos estruturados de observabilidade (Story 7.2)

Os serviços emitem uma linha `[observability]` com JSON sanitizado. Os campos `correlationId` são hashes curtos e permitem correlacionar um item sem expor `userId`, `itemId`, tokens, credenciais ou payloads:

- `quote_scheduler_cycle_started` / `quote_scheduler_cycle_finished` / `quote_scheduler_skipped` / `quote_scheduler_failed`: universo, `planned`, `executed`, `successful`, `failed`, `skipped`, `fallbacks`, `retries`, duração e projeção de quota;
- `quote_quota_projection`: `monthlyQuota`, `observedCalls`, `estimatedCalls`, `remainingCalls`, `projectedMargin` e `status` (`HEALTHY`, `NEAR_LIMIT` ou `LIMIT_REACHED`);
- `pluggy_scheduler_cycle_started` / `pluggy_scheduler_cycle_finished`: ciclos de fallback de 8 minutos e contadores de conexões;
- `pluggy_freshness_observed`: estado `FRESH`, `STALE` ou `UNAVAILABLE`, idade da última sincronização e limite de frescor, correlacionado por item;
- `pluggy_fallback_skipped`: item fresco (`reason=FRESH`) ou bloqueado por lock (`reason=LOCKED`), sem nova chamada ao provedor;
- `pluggy_sync_finished` / `pluggy_sync_failed`: resultado por item, categoria (`TRANSIENT_FAILURE`, `STALE`, `UNAVAILABLE` ou `QUOTA_LIMIT`) e contagens de contas, posições, transações e empréstimos;
- `pluggy_webhook_finished` / `pluggy_webhook_failed`: status, tentativa, retryabilidade e categoria do evento processado.

Para extrair apenas os eventos estruturados durante uma validação local, usar `docker compose logs --no-color --since=15m price-scheduler pluggy-scheduler pluggy-webhook-worker | Select-String '\[observability\]'`. Nunca anexar a saída bruta se ela contiver outra linha não sanitizada; filtrar somente o prefixo e revisar o artefato antes de compartilhar.

Se `quote_quota_projection.status` for `NEAR_LIMIT`, interromper nova promoção e confirmar `remainingCalls` contra o painel do provedor. Se for `LIMIT_REACHED`, suspender o scheduler de preços e abrir incidente. `STALE`/`UNAVAILABLE`, falhas Pluggy e retries crescentes devem ser tratados separadamente da quota; não aumentar a cadência para compensá-los.

## 5. Janela de observação e incidente

Manter observação por pelo menos 15 minutos após o healthcheck e uma janela completa de fallback/webhook quando houver alteração Pluggy. Comunicar SHA, workflow, sintoma, horário, impacto e ação tomada. Não anexar `.env`, cookies, tokens, payloads de webhook ou dados financeiros identificáveis.

## 6. Rollback seguro

0. Falha durante o deploy: o `deploy.sh` volta sozinho à tag anterior (a migration roda antes de recriar qualquer serviço). Rollback manual: ver `deploy/hetzner/README.md` (imagens anteriores ficam no servidor, `release.env` guarda a tag).
1. Identificar o SHA anterior aprovado no PR/deploy imediatamente anterior.
2. Se o problema for aplicação, abrir PR de revert do commit de release e repetir os gates; não fazer force-push.
3. Após o merge do revert, disparar *Release images* de novo e repetir health, autenticação, resumo, cotações, Pluggy e logs.
4. Se a falha envolver migração, interromper novas escritas, preservar o banco e executar o procedimento de restauração aprovado pelo operador de banco em ambiente controlado. Não executar `drizzle-kit drop`, `docker compose down -v` ou restauração destrutiva em produção.
5. Validar que scheduler, worker, bot e remote MCP voltaram ao mesmo SHA/configuração compatível. O rollback nunca reativa CRUD manual, sessões legadas ou credenciais em URL.

### Dry-run obrigatório

O ensaio de rollback usa uma branch temporária ou ambiente isolado: simular health falho, migração falha e cron incorreto; confirmar que o pipeline interrompe a promoção, preserva logs sanitizados e permite retornar ao SHA anterior. O ambiente E2E deve ser destruído apenas após a coleta de evidência sanitizada.

## 7. Evidência mínima do release

- SHA promovido e SHA anterior;
- URL do PR e IDs dos workflows de PR, E2E e deploy;
- saída sanitizada de health, `docker compose ps` e logs dos schedulers;
- resultado do `npm run e2e:gate`;
- confirmação de 9 ETFs, orçamento, frescor Pluggy e CRUD manual bloqueado;
- resultado do dry-run de rollback e eventual decisão de abortar/promover.
