#!/usr/bin/env bash
# Comando forcado da chave de deploy do GitHub Actions (authorized_keys: restrict,command="…/deploy-gate.sh").
# Seja o que for que o cliente pedir, a chave so executa `deploy <commit de 7 caracteres>`; o resto e recusado.
set -euo pipefail

request=${SSH_ORIGINAL_COMMAND:-}
if [[ $request =~ ^deploy\ ([0-9a-f]{7})$ ]]; then
  exec /opt/paridade-risco-mobile/bin/deploy.sh "${BASH_REMATCH[1]}"
fi
echo "refused: only 'deploy <7-char commit>' is allowed" >&2
exit 2
