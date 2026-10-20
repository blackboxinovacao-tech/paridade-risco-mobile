#!/usr/bin/env bash
# Publica um release construido pelo workflow "Release images": baixa as imagens, faz backup do banco,
# troca a tag, roda a migration com a imagem nova, recria API + workers + bot + remote-mcp e espera ficar
# saudavel. Migration com falha deixa tudo como estava; app que nao fica saudavel volta para a tag anterior
# (o banco continua migrado: as migrations devem ser aditivas).
# Uso: deploy.sh <commit de 7 caracteres>
set -euo pipefail
umask 077

rev=${1:?uso: deploy.sh <commit de 7 caracteres>}
[[ $rev =~ ^[0-9a-f]{7}$ ]] || { echo "o commit deve ter 7 caracteres hex" >&2; exit 2; }
PARIDADE_DIR=${PARIDADE_DIR:-/opt/paridade-risco-mobile}
DB_CONTAINER=${DB_CONTAINER:-postgres}
DB_ADMIN=${DB_ADMIN:-postgres}
DB_NAME=${DB_NAME:-paridaderisco}
HEALTH_TIMEOUT_SECONDS=${HEALTH_TIMEOUT_SECONDS:-180}
KEEP_AUTO_BACKUPS=${KEEP_AUTO_BACKUPS:-5}
cd "$PARIDADE_DIR"

# Um deploy por vez, tambem contra um manual iniciado com este script.
exec 9> "$PARIDADE_DIR/releases/deploy.lock"
flock -n 9 || { echo "outro deploy esta rodando" >&2; exit 3; }

stamp=$(date -u +%Y%m%dT%H%M%SZ)
log="$PARIDADE_DIR/releases/deploy-$rev-$stamp.log"
exec > >(tee -a "$log") 2>&1
dc() { docker compose -p paridade-risco-mobile --env-file .env --env-file release.env -f compose.yml "$@"; }
say() { echo "[$(date -u +%H:%M:%S)] $*"; }

for f in .env compose.yml release.env secrets/telegram-bot.env; do
  [[ -r $f ]] || { echo "falta $PARIDADE_DIR/$f" >&2; exit 2; }
done
previous=$(sed -n 's/^PARIDADE_TAG=//p' release.env)
[[ $previous =~ ^[0-9a-z._-]+$ ]] || { echo "nao consegui ler PARIDADE_TAG em release.env" >&2; exit 2; }
if [[ $previous == "$rev" ]]; then say "$rev ja esta publicado"; exit 0; fi
say "publicando $rev sobre $previous"

bin/fetch-release.sh "$rev"

backup_base="backups/predeploy-$rev-$stamp"
docker exec "$DB_CONTAINER" pg_dump -U "$DB_ADMIN" -d "$DB_NAME" -Fc > "$backup_base.dump"
docker exec -i "$DB_CONTAINER" pg_restore --list < "$backup_base.dump" > /dev/null
cp release.env "$backup_base.release.env"
printf 'rev=%s\nprevious=%s\ncreated=%s\nsize=%s\n' "$rev" "$previous" "$stamp" "$(du -h "$backup_base.dump" | cut -f1)" > "$backup_base.meta"
say "backup $backup_base.dump ($(du -h "$backup_base.dump" | cut -f1))"

restore_tags() { cp "$backup_base.release.env" release.env; }
sed -i "s/^PARIDADE_TAG=.*/PARIDADE_TAG=$rev/" release.env
dc config --quiet

if ! dc --profile tools run --rm migrate; then
  restore_tags
  say "migration falhou: release.env restaurado, nada foi recriado; backup em $backup_base.dump"
  exit 1
fi

wait_healthy() { # <servico> <segundos>
  local deadline=$((SECONDS + $2)) health=starting
  while (( SECONDS < deadline )); do
    health=$(docker inspect --format '{{.State.Health.Status}}' "$(dc ps -q "$1")" 2>/dev/null || echo missing)
    [[ $health == healthy ]] && return 0
    sleep 5
  done
  say "$1 esta $health apos $2 s"
  return 1
}
rollback() {
  say "voltando para $previous"
  dc logs --since 5m app remote-mcp 2>/dev/null | tail -40 || true
  restore_tags
  dc up -d --no-deps --force-recreate app
  wait_healthy app "$HEALTH_TIMEOUT_SECONDS" || true
  dc up -d --no-deps --force-recreate price-scheduler pluggy-scheduler pluggy-webhook-worker telegram-bot remote-mcp || true
}

dc up -d --no-deps --force-recreate app
wait_healthy app "$HEALTH_TIMEOUT_SECONDS" || { rollback; exit 1; }
say "app $rev saudavel"

# Corte unico: o remote-mcp antigo pertence ao projeto Compose "remote-mcp" e tem o mesmo nome.
old_project=$(docker inspect --format '{{index .Config.Labels "com.docker.compose.project"}}' paridade-risco-remote-mcp 2>/dev/null || true)
if [[ -n $old_project && $old_project != paridade-risco-mobile ]]; then
  say "removendo paridade-risco-remote-mcp do projeto antigo '$old_project'"
  docker rm -f paridade-risco-remote-mcp > /dev/null
fi

dc up -d --no-deps --force-recreate price-scheduler pluggy-scheduler pluggy-webhook-worker telegram-bot remote-mcp
wait_healthy remote-mcp 60 || { rollback; exit 1; }
sleep 10
for svc in price-scheduler pluggy-scheduler pluggy-webhook-worker telegram-bot; do
  [[ $(docker inspect --format '{{.State.Status}}' "$(dc ps -q "$svc")" 2>/dev/null || echo missing) == running ]] \
    || { say "$svc nao esta rodando"; rollback; exit 1; }
done
say "todos os servicos de $rev no ar"

# O host e compartilhado: mantem so esta tag e a anterior (tags `latest`, `rollback-*` e nao-sha ficam), nunca poda global.
for repo in paridade-risco-api paridade-risco-telegram-bot paridade-risco-remote-mcp; do
  docker images --format '{{.Tag}}' "$repo" | grep -E '^[0-9a-f]{7}$' | while read -r tag; do
    [[ $tag == "$rev" || $tag == "$previous" ]] || docker rmi "$repo:$tag" > /dev/null 2>&1 || true
  done
done
find releases -maxdepth 1 -name 'images-*.tar.gz' ! -name "images-$rev.tar.gz" -delete
ls -1 backups/predeploy-*.dump 2>/dev/null | sort | head -n -"$KEEP_AUTO_BACKUPS" | while read -r old; do rm -f "${old%.dump}".*; done
say "pronto: $rev publicado, $previous mantido para rollback; log $log"
