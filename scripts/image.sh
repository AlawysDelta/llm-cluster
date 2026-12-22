#!/usr/bin/env bash
# Costruisce l'immagine di qwen4-engine, la pubblica nel registry del cluster e aggiorna il tag nel manifest.
# Basta lanciarlo su un nodo: gli altri la scaricano da lì.
# Uso: ./scripts/image.sh [cartella di qwen4-engine]      (predefinita: ../qwen4-engine)
set -euo pipefail
cd "$(dirname "$0")/.."
SRC="${1:-../qwen4-engine}"
MANIFEST=platform/qwen4-engine/qwen4-engine.yaml
fail() { echo "ERRORE: $*" >&2; exit 1; }

[[ -f "$SRC/Containerfile" ]] || fail "non trovo $SRC/Containerfile"
[[ -z "$(git -C "$SRC" status --porcelain)" ]] || fail "$SRC ha modifiche non salvate: il tag è il commit, quindi fai prima il commit"
[[ -e /etc/containers/registries.conf.d/llm-cluster.conf ]] || fail "questo PC non conosce registry.llm: ./scripts/node.sh <nome del nodo>"
REGISTRY=10.43.0.50:5000      # per i nodi è registry.llm, ma Podman usa quel nome solo per scaricare
curl -sf -m 5 -o /dev/null "http://$REGISTRY/v2/" || fail "il registry non risponde: kubectl -n registry get pods"
IMAGE="registry.llm/qwen4-engine:$(git -C "$SRC" rev-parse --short=7 HEAD)"

podman build -t "$IMAGE" "$SRC"
podman push --tls-verify=false "$IMAGE" "$REGISTRY/${IMAGE#*/}"

if ! grep -qF "image: $IMAGE" "$MANIFEST"; then
  sed -i "s|image: .*/qwen4-engine:.*|image: $IMAGE|" "$MANIFEST"
  echo "Tag aggiornato in $MANIFEST: git commit, git push, poi Sync di qwen4-engine in Argo CD"
fi
