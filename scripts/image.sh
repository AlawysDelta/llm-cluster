#!/usr/bin/env bash
# Costruisce l'immagine di qwen4-engine, la passa a CRI-O su questo nodo e aggiorna il tag nel manifest.
# Uso: ./scripts/image.sh [cartella di qwen4-engine]      (predefinita: ../qwen4-engine)
set -euo pipefail
cd "$(dirname "$0")/.."
SRC="${1:-../qwen4-engine}"
MANIFEST=platform/qwen4-engine/qwen4-engine.yaml
fail() { echo "ERRORE: $*" >&2; exit 1; }

[[ -f "$SRC/Containerfile" ]] || fail "non trovo $SRC/Containerfile"
[[ -z "$(git -C "$SRC" status --porcelain)" ]] || fail "$SRC ha modifiche non salvate: il tag è il commit, quindi fai prima il commit"
IMAGE="localhost/qwen4-engine:$(git -C "$SRC" rev-parse --short=7 HEAD)"

podman build -t "$IMAGE" "$SRC"
# CRI-O e il Podman di root usano lo stesso archivio, /var/lib/containers/storage
podman save -q "$IMAGE" | sudo podman load -q

if ! grep -qF "image: $IMAGE" "$MANIFEST"; then
  sed -i "s|image: localhost/qwen4-engine:.*|image: $IMAGE|" "$MANIFEST"
  echo "Tag aggiornato in $MANIFEST: git commit, git push, poi Sync di qwen4-engine in Argo CD"
fi
