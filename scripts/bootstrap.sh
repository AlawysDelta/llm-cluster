#!/usr/bin/env bash
# Installa Flannel e Argo CD, che pensa al resto. Da lanciare su llm-1 dopo kubeadm init. Si può rilanciare.
set -euo pipefail
cd "$(dirname "$0")/.."
export KUBECONFIG="${KUBECONFIG:-$HOME/.kube/config}"
KEY="${ARGOCD_SSH_KEY:-$HOME/.ssh/argocd_llm}"
REPO=$(awk '/repoURL:/ {print $2; exit}' platform/argocd/root.yaml)
fail() { echo "ERRORE: $*" >&2; exit 1; }

# --- Controlli prima di toccare il cluster ---
for c in kubectl helm git openssl; do command -v "$c" >/dev/null || fail "manca il comando $c"; done
[[ "$REPO" != *CHANGE-ME* ]] || fail "imposta l'URL del repo: ./scripts/set-repo.sh <url>"
[[ -f "$KEY" ]] || fail "manca la deploy key $KEY"
GIT_SSH_COMMAND="ssh -i $KEY -o IdentitiesOnly=yes -o BatchMode=yes" \
  git ls-remote --exit-code "$REPO" main >/dev/null || fail "la deploy key non legge il branch main di $REPO"
kubectl get node llm-1 >/dev/null || fail "non trovo il nodo llm-1: contesto kubectl giusto?"

# --- Rete dei pod: senza, il nodo resta NotReady e Argo CD non parte. Poi la gestisce Argo CD ---
kubectl apply --server-side --force-conflicts -k platform/flannel
kubectl wait --for=condition=Ready --timeout=180s node/llm-1 ||
  fail "llm-1 non diventa Ready: kubectl -n kube-flannel logs ds/kube-flannel-ds"

# --- Secret: nascono qui, mai in Git ---
for ns in argocd monitoring llm; do
  kubectl create namespace "$ns" --dry-run=client -o yaml | kubectl apply -f -
done
kubectl -n argocd create secret generic repo-llm \
  --from-literal=type=git --from-literal=url="$REPO" \
  --from-file=sshPrivateKey="$KEY" --dry-run=client -o yaml |
  kubectl label --local -f - argocd.argoproj.io/secret-type=repository -o yaml |
  kubectl apply -f -
kubectl -n monitoring get secret grafana-admin >/dev/null 2>&1 ||
  kubectl -n monitoring create secret generic grafana-admin \
    --from-literal=admin-user=admin --from-literal=admin-password="$(openssl rand -base64 24)"
kubectl -n llm get secret qwen4-api-key >/dev/null 2>&1 ||
  kubectl -n llm create secret generic qwen4-api-key \
    --from-literal=api-key="$(openssl rand -hex 32)"

# --- Argo CD, poi il resto da Git ---
if ! kubectl -n argocd get application argocd >/dev/null 2>&1; then
  helm upgrade --install argocd argo-cd \
    --repo https://argoproj.github.io/argo-helm --version 10.20.9 \
    --namespace argocd -f platform/argocd/values.yaml --wait --timeout 10m
fi
kubectl apply -f platform/argocd/root.yaml
echo "Fatto. Segui l'avanzamento: kubectl -n argocd get applications -w"
