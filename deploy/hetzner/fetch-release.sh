#!/usr/bin/env bash
# Baixa as imagens construidas pelo workflow "Release images" para um commit, confere o SHA-256 que o
# workflow registrou e carrega no Docker. O deploy.sh chama este script; ele tambem roda sozinho.
# Uso: fetch-release.sh <commit de 7 caracteres>
set -euo pipefail
umask 077

rev=${1:?uso: fetch-release.sh <commit de 7 caracteres>}
[[ $rev =~ ^[0-9a-f]{7}$ ]] || { echo "o commit deve ter 7 caracteres hex" >&2; exit 2; }
PARIDADE_DIR=${PARIDADE_DIR:-/opt/paridade-risco-mobile}
REPO=${PARIDADE_REPO:-blackboxinovacao-tech/paridade-risco-mobile}
TOKEN_FILE=$PARIDADE_DIR/secrets/github_actions_read
[[ -r $TOKEN_FILE ]] || { echo "falta $TOKEN_FILE (token fine-grained, Actions: read)" >&2; exit 2; }

work=$(mktemp -d "$PARIDADE_DIR/releases/fetch.XXXXXX")
trap 'rm -rf "$work"' EXIT
api() { curl --fail --silent --show-error --max-time 60 -H "Authorization: Bearer $(cat "$TOKEN_FILE")" -H "Accept: application/vnd.github+json" "$@"; }

api "https://api.github.com/repos/$REPO/actions/artifacts?name=images-$rev&per_page=5" > "$work/list.json"
url=$(python3 - "$work/list.json" <<'PY'
import json, sys
artifacts = [a for a in json.load(open(sys.argv[1]))["artifacts"] if not a["expired"]]
print(artifacts[0]["archive_download_url"] if artifacts else "")
PY
)
[[ -n $url ]] || { echo "nenhum artefato images-$rev valido (rode o workflow; artefatos duram 1 dia)" >&2; exit 1; }

curl --fail --silent --show-error --location --max-time 900 -H "Authorization: Bearer $(cat "$TOKEN_FILE")" -o "$work/artifact.zip" "$url"
python3 -c "import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" "$work/artifact.zip" "$work"
(cd "$work" && sha256sum -c "images-$rev.tar.gz.sha256")

mv "$work/images-$rev.tar.gz" "$PARIDADE_DIR/releases/images-$rev.tar.gz"
chmod 0600 "$PARIDADE_DIR/releases/images-$rev.tar.gz"
gunzip -c "$PARIDADE_DIR/releases/images-$rev.tar.gz" | docker load
echo "imagens $rev carregadas"
