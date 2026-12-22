#!/usr/bin/env bash
# Imposta l'URL SSH del repo in tutte le Application di Argo CD.
# Uso: ./scripts/set-repo.sh git@github.com:<utente>/<repo>.git
set -euo pipefail
cd "$(dirname "$0")/.."

NEW="${1:?Uso: $0 git@github.com:<utente>/<repo>.git}"
[[ "$NEW" == git@*:*.git ]] || { echo "Serve un URL SSH, per esempio git@github.com:utente/llm-cluster.git" >&2; exit 1; }
OLD=$(awk '/repoURL:/ {print $2; exit}' platform/argocd/root.yaml)

FILES=$(grep -rlF --include='*.yaml' "repoURL: $OLD" platform)
sed -i "s|repoURL: $OLD|repoURL: $NEW|" $FILES
echo "URL aggiornato in $(echo "$FILES" | wc -l) file: $OLD -> $NEW"
echo "Ricorda: git commit e git push, Argo CD legge da lì."
