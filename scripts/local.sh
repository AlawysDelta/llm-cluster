#!/usr/bin/env bash
# Versione leggera per i test su un solo PC: rete, volumi, registry, GPU e motore, senza Argo CD, Gateway e metriche.
# Applica i file di questa cartella così come sono, anche senza commit. Da lanciare dopo kubeadm init. Si può rilanciare.
set -euo pipefail
cd "$(dirname "$0")/.."
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/config}"
fail() { echo "ERRORE: $*" >&2; exit 1; }
kubectl get node llm-1 >/dev/null || fail "non trovo il nodo llm-1: contesto kubectl giusto?"
! kubectl -n argocd get application qwen4-engine >/dev/null 2>&1 || fail "qui c'è già Argo CD: usa il Sync di qwen4-engine"

apply() { kubectl apply --server-side --force-conflicts "$@"; }
apply -k platform/flannel
kubectl wait --for=condition=Ready --timeout=180s node/llm-1 ||
  fail "llm-1 non diventa Ready: kubectl -n kube-flannel logs ds/kube-flannel-ds"
apply -k platform/local-path
apply -f platform/amd-device-plugin
for ns in registry llm; do kubectl create namespace $ns --dry-run=client -o yaml | kubectl apply -f -; done
apply -f platform/registry
kubectl -n llm get secret qwen4-api-key >/dev/null 2>&1 ||
  kubectl -n llm create secret generic qwen4-api-key --from-literal=api-key="$(openssl rand -hex 32)"
apply -f platform/qwen4-engine/qwen4-engine.yaml      # senza route.yaml, che richiede il Gateway

cat <<'FINE'
Fatto. La prima volta: ./scripts/image.sh, che riempie il registry, poi di nuovo ./scripts/local.sh
Avanzamento:          kubectl -n llm get pods -w
Quando è Ready:       kubectl -n llm port-forward svc/qwen4-engine 9932
Poi, altrove:         URL=http://127.0.0.1:9932 ./scripts/bench.sh
FINE
