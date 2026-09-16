# Sincronização Pluggy — contrato operacional e runtime

Este documento descreve o fluxo vigente da Pluggy e separa três estados que não devem ser confundidos: atualização do Item no provedor, notificação por webhook e persistência dos dados no Paridade Risco.

## 1. Fluxo principal: webhook

1. A Pluggy atualiza o Item por auto-sync do provedor ou por uma atualização iniciada pelo usuário.
2. A Pluggy envia um evento ao endpoint público `/api/integrations/pluggy/webhook`.
3. A API autentica o webhook, deduplica por `eventId` e persiste o evento.
4. O `pluggy-webhook-worker` processa eventos financeiros acionáveis.
5. Para `item/created`, `item/updated`, `item/login_succeeded` e eventos de transação, o worker consulta a API Pluggy e persiste contas, investimentos, transações e empréstimos.

O webhook é um sinal de mudança; ele não transporta toda a projeção financeira usada pela aplicação. Eventos como `connector/status_updated` descrevem a saúde de um conector, não um Item financeiro, e não comprovam que a carteira foi sincronizada.

## 2. Fallback de 8 minutos

O `pluggy-scheduler` roda a cada 8 minutos. Em cada ciclo ele:

- ignora conexões cujo último sync local terminou com sucesso dentro da janela corrente de 8 minutos;
- consulta a API Pluggy quando o sync local está ausente, falhou ou venceu;
- usa o mesmo lock por usuário do fluxo de webhook para evitar concorrência;
- atualiza as mesmas projeções de contas, investimentos, transações e empréstimos.

O fallback não solicita uma nova coleta à instituição financeira. Ele copia para o banco do Paridade Risco o snapshot mais recente já disponível na Pluggy. A atualização da instituição para a Pluggy continua sendo responsabilidade do auto-sync do provedor ou do fluxo de atualização/reautorização do usuário.

O fallback existe para recuperação quando um webhook é perdido, atrasado, desabilitado, rejeitado ou quando API/worker ficaram indisponíveis. Se um webhook acionável acabou de sincronizar o Item, o ciclo periódico encontra o dado `FRESH` e não faz uma chamada duplicada.

A política compara janelas inteiras de minuto, pois o cron dispara com precisão de minuto e a conclusão registra também os segundos gastos na sincronização. Isso impede que uma execução encerrada poucos segundos depois do gatilho faça o próximo ciclo ser pulado e transforme, na prática, a cadência de 8 em 16 minutos.

## 3. Fontes de verdade

| Evidência | O que comprova | O que não comprova |
|---|---|---|
| Código em `apps/api/src/lib/pluggy` | contrato e regras implementadas | que os processos estão ativos |
| `docker-compose.yml` e `apps/api/docker-compose.hetzner.yml` | topologia esperada | que produção está igual |
| `/opt/paridade-risco-mobile/docker-compose.yml` na Hetzner | configuração solicitada ao runtime | que todos os containers estão saudáveis |
| `docker ps`, `docker inspect` e logs | processos e configuração efetivamente ativos | que houve persistência no banco |
| `pluggy_sync_runs`, frescor e projeções | sync concluído e dados persistidos | que o webhook originou o sync |
| Webhooks da aplicação Pluggy | URL, evento e cabeçalho cadastrados | que um evento de Item foi entregue e processado |

Nunca concluir que a sincronização automática funciona apenas porque o código, uma variável ou um webhook existe. A validação exige serviço ativo, log do gatilho e `pluggy_sync_runs` concluído.

## 4. Topologia obrigatória de produção

No servidor Hetzner, o Compose efetivo fica em `/opt/paridade-risco-mobile/docker-compose.yml`. A topologia mínima relacionada à aplicação deve conter:

- `app`;
- `price-scheduler`;
- `pluggy-scheduler`;
- `pluggy-webhook-worker`;
- `telegram-bot`.

O `pluggy-scheduler` deve usar `PLUGGY_SYNC_CRON=*/8 * * * *`, `PLUGGY_SYNC_TIMEZONE=America/Sao_Paulo`, `PLUGGY_SYNC_RUN_ON_START=false` e `restart: unless-stopped`.

## 5. Gate contra divergência

Antes e depois de cada deploy:

1. Conferir a topologia esperada nos manifests versionados.
2. Conferir no servidor os containers realmente ativos e seus contadores de restart.
3. Confirmar nos logs `pluggy_scheduler_started`, `pluggy_scheduler_cycle_finished` e o estado de frescor.
4. Confirmar no banco ao menos um `pluggy_sync_runs.status=SUCCEEDED` recente e nenhum `RUNNING` abandonado.
5. Conferir o webhook da aplicação Pluggy sem registrar URL com segredo, valor de cabeçalho, payload ou credenciais.
6. Abortar a promoção se `pluggy-scheduler` ou `pluggy-webhook-worker` estiver ausente, reiniciando ou incompatível com o manifesto.

## 6. Estado operacional verificado em 2026-09-15

- endpoint público saudável;
- webhook da aplicação configurado para `all`, com cabeçalho autenticado;
- `pluggy-webhook-worker` ativo;
- `pluggy-scheduler` restaurado no Compose efetivo da Hetzner;
- sincronização inicial concluída com sucesso e sem run travado;
- cron final de 8 minutos ativo, sem execução automática adicional no restart;
- regra de vencimento alinhada ao cron por janelas inteiras de minuto, evitando cadência efetiva dobrada;
- evento financeiro real `item/updated` ainda pendente de validação ponta a ponta, pois a tentativa controlada de atualização do Item foi recusada pela Pluggy com HTTP 400.

Eventos `connector/status_updated` recebidos não devem ser usados como evidência de sincronização financeira.

## 7. Referências externas

- [Pluggy — Webhooks](https://docs.pluggy.ai/docs/webhooks)
- [Pluggy — Atualização e auto-sync de Item](https://docs.pluggy.ai/docs/data-sync-update-an-item)
- [Pluggy — Atualizar Item pela API](https://docs.pluggy.ai/reference/items-update)
