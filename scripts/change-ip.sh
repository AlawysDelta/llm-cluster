#!/usr/bin/env bash
# Adatta il cluster a un nuovo IP Tailscale di llm-1: certificati, control plane, kube-proxy e kubectl.
# Volumi, Secret e Argo CD restano. Prima copia /etc/kubernetes ed etcd in /var/backups. Da lanciare su llm-1, con un solo nodo.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "ERRORE: $*" >&2; exit 1; }
K=/etc/kubernetes
[[ $EUID -ne 0 ]] || fail "lancialo con il tuo utente, sudo lo chiede lo script"
sudo test -e $K/manifests/etcd.yaml || fail "qui non c'è un control plane"
NEW=$(tailscale ip -4 | head -1)
[[ "$NEW" == 100.* ]] || fail "Tailscale non è collegato"
# dalla copia di admin.conf: resta giusto anche se lo script si è interrotto a metà
OLD=$(sudo grep -oE 'server: https://[0-9.]+' $K/admin.conf | cut -d/ -f3)
[[ -n "$OLD" ]] || fail "non trovo l'IP attuale in $K/admin.conf"
[[ "$OLD" != "$NEW" ]] || fail "il cluster usa già $NEW"
echo "$OLD -> $NEW"

echo "Spengo i container..."
sudo systemctl stop kubelet
sudo systemctl start crio
C=$(sudo crictl ps -q); [[ -z "$C" ]] || sudo crictl stop --timeout 30 $C >/dev/null || true
P=$(sudo crictl pods -q --state ready); [[ -z "$P" ]] || sudo crictl stopp $P >/dev/null

B=/var/backups/llm-cluster-$(date +%Y%m%d-%H%M%S)
sudo install -d -m 700 "$B"
sudo cp -a --reflink=auto $K "$B/kubernetes"
sudo cp -a --reflink=auto /var/lib/etcd "$B/etcd"
echo "Copia di sicurezza in $B"

swap() { sed "s/\b${OLD//./\\.}\b/$NEW/g"; }
for f in $(sudo find $K/manifests -name '*.yaml') $(sudo find $K -maxdepth 1 -name '*.conf' ! -name admin.conf); do
  sudo cat "$f" | swap | sudo tee "$f.nuovo" >/dev/null
  sudo cat "$f.nuovo" | sudo tee "$f" >/dev/null; sudo rm "$f.nuovo"
done
./scripts/node.sh llm-1
sudo rm -f $K/pki/apiserver.{crt,key} $K/pki/etcd/{server,peer}.{crt,key}
for c in apiserver etcd-server etcd-peer; do sudo kubeadm init phase certs $c --config $K/llm-cluster.yaml; done
sudo cat "$B/kubernetes/admin.conf" | swap | sudo tee $K/admin.conf >/dev/null
mkdir -p ~/.kube
[[ ! -f ~/.kube/config ]] || cp -p ~/.kube/config ~/.kube/config.vecchio
sudo install -m 600 -o "$USER" -g "$(id -gn)" $K/admin.conf ~/.kube/config
export KUBECONFIG=~/.kube/config

echo "Riaccendo..."
sudo systemctl enable -q --now kubelet
for i in $(seq 90); do kubectl get --raw /readyz >/dev/null 2>&1 && break; sleep 2; done
kubectl get --raw /readyz >/dev/null || fail "l'API server non risponde: sudo crictl ps -a, poi journalctl -u kubelet -e"
for cm in kube-system/kube-proxy kube-system/kubeadm-config kube-public/cluster-info; do
  kubectl -n "${cm%/*}" get configmap "${cm#*/}" -o yaml | swap | kubectl replace -f -
done
kubectl -n kube-system rollout restart ds/kube-proxy
kubectl -n kube-system rollout status ds/kube-proxy --timeout=180s
kubectl wait --for=condition=Ready node/llm-1 --timeout=180s
kubectl get nodes -o wide
echo "Fatto. Gli altri pod ripartono nei prossimi minuti: kubectl get pods -A -w"
