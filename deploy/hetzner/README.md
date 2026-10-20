# Deploy da producao na Hetzner

Fluxo: `master` com CI verde -> Actions > **Release images** > *Run workflow* -> o runner Arm constroi as 3 imagens
(`paridade-risco-api`, `-telegram-bot`, `-remote-mcp`) e a Hetzner publica via `deploy-gate.sh` -> `deploy.sh`:
baixa as imagens, faz `pg_dump`, troca a tag, roda a migration com a imagem nova, recria API + workers + bot +
remote-mcp, espera ficar saudavel e **volta sozinha** para a tag anterior se algo falhar.
Nada e compilado na Hetzner. Plano completo: `plano-deploy-paridade-risco.md` (repositorio de infraestrutura do Fernando).

## Layout no servidor (`/opt/paridade-risco-mobile`)
```
.env                       # ja existe (segredos da API); nao versionado
compose.yml                # copia de deploy/hetzner/compose.yml
release.env                # PARIDADE_TAG=<tag atual>; reescrito pelo deploy.sh
bin/{deploy-gate,deploy,fetch-release}.sh
secrets/github_actions_read   # token fine-grained, Actions: read (modo 600)
secrets/telegram-bot.env      # copia de repo/packages/telegram-bot/.env (modo 600)
releases/                  # artefatos baixados, logs e deploy.lock
backups/                   # predeploy-<sha>-<data>.dump (+ .meta, .release.env); mantem os 5 ultimos
```
A chave de deploy do GitHub so executa `deploy <sha7>` (`authorized_keys`:
`restrict,command="/opt/paridade-risco-mobile/bin/deploy-gate.sh" ssh-ed25519 AAAA… github-actions-deploy@paridade-risco-mobile`).

## Instalacao (uma vez; feita com o Fernando, nada disso roda sozinho)
```bash
cd /opt/paridade-risco-mobile
install -d -m 700 bin secrets releases
install -m 755 deploy-gate.sh deploy.sh fetch-release.sh bin/       # arquivos de deploy/hetzner/ deste repo
install -m 644 compose.yml compose.yml
install -m 600 repo/packages/telegram-bot/.env secrets/telegram-bot.env   # copia; o original fica
printf 'PARIDADE_TAG=latest\n' > release.env && chmod 600 release.env      # tag que roda hoje
# token do GitHub (nao cole em chat): editar secrets/github_actions_read, modo 600
docker compose -p paridade-risco-mobile --env-file .env --env-file release.env -f compose.yml config --quiet
```
Backup do compose atual antes de tudo: `cp docker-compose.yml docker-compose.yml.bak-AAAAMMDD`.
No **primeiro corte** o `deploy.sh` recria todos os containers e remove o `paridade-risco-remote-mcp` do projeto
Compose antigo (`remote-mcp`), que tem o mesmo nome. Faca fora do horario de mercado (os workers de preco rodam
seg-sex 10h-17h30; o de Pluggy roda a cada 8 min).

## Rollback
- Automatico: migration com falha nao recria nada; app nao saudavel volta para a tag anterior.
- Manual: `ssh root@n8n 'cd /opt/paridade-risco-mobile && bin/deploy.sh <sha7 anterior>'` (precisa que as imagens
  ainda estejam carregadas; o deploy.sh mantem a atual e a anterior) ou restaurar `backups/predeploy-<sha>-<data>.dump`
  com `docker exec -i postgres pg_restore -U postgres -d paridaderisco --clean --if-exists < arquivo.dump`.
- O banco **nao** volta sozinho: as migrations devem ser aditivas.

## Observacoes
- O compose reflete o que roda hoje (verificado em 2026-10-20). O `docker-compose.yml` da raiz do repo e outro (dev) e
  nao e usado em producao.
- `migrate` (perfil `tools`) usa a imagem nova e o mesmo `.env`; `drizzle-kit migrate` roda em `/app/apps/api`.
