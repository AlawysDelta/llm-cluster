#!/usr/bin/env bash
# Prepara questo PC come nodo di un cluster kubeadm. Serve Tailscale già collegato. Si può rilanciare.
# Uso: ./scripts/node.sh <nome del nodo>      per esempio llm-1
set -euo pipefail
cd "$(dirname "$0")/.."
NAME="${1:?Uso: $0 <nome del nodo>}"
fail() { echo "ERRORE: $*" >&2; exit 1; }

# --- Controlli prima di toccare il sistema ---
[[ $EUID -ne 0 ]] || fail "lancialo con il tuo utente, sudo lo chiede lo script"
[[ "$NAME" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || fail "nome non valido: solo minuscole, cifre e trattini"
for c in kubeadm kubelet kubectl containerd tailscale; do command -v "$c" >/dev/null || fail "manca $c (passo 3 di docs/setup.md)"; done
[[ "$(containerd --version)" =~ \ v?([0-9]+)\.[0-9]+\.[0-9]+ && ${BASH_REMATCH[1]} -ge 2 ]] || fail "serve containerd 2 o successivo: ./scripts/packages.sh"
IP=$(tailscale ip -4 2>/dev/null | head -1) || true
[[ "$IP" == 100.* ]] || fail "Tailscale non è collegato: sudo tailscale up"
[[ ! -e /usr/local/bin/k3s ]] || fail "k3s è ancora installato: /usr/local/bin/k3s-uninstall.sh"
for s in docker firewalld; do
  ! systemctl is-active -q "$s" || fail "$s è attivo e può bloccare il traffico dei pod: sudo systemctl disable --now $s"
done
# su Ubuntu il servizio ufw risulta attivo anche a firewall spento
! command -v ufw >/dev/null || ! sudo ufw status | grep -q '^Status: active' || fail "ufw è attivo e può bloccare il traffico dei pod: sudo ufw disable"
! command -v getenforce >/dev/null || [[ "$(getenforce)" != Enforcing ]] ||
  fail "SELinux blocca i volumi dei pod. Rendilo permissivo: sudo setenforce 0; sudo sed -i 's/^SELINUX=enforcing/SELINUX=permissive/' /etc/selinux/config"
PODMAN=/etc/cni/net.d/87-podman-bridge.conflist      # di Debian e Ubuntu: Podman non la usa più, containerd invece sì
OLD=$(sudo find /etc/cni/net.d -mindepth 1 ! -name 10-flannel.conflist ! -path $PODMAN ! -name '.*' ! -name '*~' 2>/dev/null || true)
[[ -z "$OLD" ]] || fail "restano configurazioni di rete di un altro cluster, spostale altrove:"$'\n'"$OLD"

# --- File di sistema: i precedenti restano accanto, con una ~ in fondo ---
put() { # origine destinazione [permessi]
  sudo cmp -s "$1" "$2" || { sudo install -D -b -m "${3:-644}" "$1" "$2"; echo "scritto $2"; }
}
TMP=$(mktemp); trap 'rm -f "$TMP"' EXIT
fill() { sed "s/NODE_NAME/$NAME/g; s/NODE_IP/$IP/g; s/KUBE_VERSION/$(kubelet --version | awk '{print $2}')/" "$1" > "$TMP"; }
! sudo test -e $PODMAN || { sudo mv $PODMAN $PODMAN~; echo "messo da parte $PODMAN"; }
put node/containerd.toml          /etc/containerd/config.toml
put node/tailscale-ready          /usr/local/sbin/tailscale-ready 755
put node/tailscale-ready.service  /etc/systemd/system/tailscale-ready.service
put node/kubelet-tailscale.conf   /etc/systemd/system/kubelet.service.d/20-tailscale.conf
put node/crictl.yaml              /etc/crictl.yaml
put node/modules.conf             /etc/modules-load.d/llm-cluster.conf
put node/sysctl.conf              /etc/sysctl.d/99-llm-cluster.conf
fill node/kubelet.env; put "$TMP" /etc/kubernetes/llm-kubelet.env
[[ ! -d /etc/NetworkManager ]] || put node/networkmanager.conf /etc/NetworkManager/conf.d/kubernetes.conf
if systemctl is-active -q systemd-networkd && [[ -n "$(put node/networkd.conf /etc/systemd/networkd.conf.d/llm-cluster.conf)" ]]; then
  sudo systemctl restart systemd-networkd
fi
grep -qE "^$IP[[:space:]]+$NAME\$" /etc/hosts || echo "$IP $NAME" | sudo tee -a /etc/hosts >/dev/null

fill node/kubeadm.yaml
kubeadm config validate --config "$TMP" >/dev/null
put "$TMP" /etc/kubernetes/llm-cluster.yaml

# --- Servizi ---
sudo modprobe -a overlay br_netfilter
sudo sysctl -q -p /etc/sysctl.d/99-llm-cluster.conf
sudo systemctl daemon-reload
! systemctl is-active -q NetworkManager || sudo systemctl reload NetworkManager
sudo systemctl enable -q --now tailscale-ready containerd
sudo systemctl restart containerd          # rilegge la configurazione; i container accesi restano accesi
sudo systemctl enable -q kubelet

# altrove il repository di Kubernetes contiene una sola versione minore
! command -v pacman-conf >/dev/null || pacman-conf IgnorePkg | grep -qx kubelet ||
  echo "ATTENZIONE: kubelet e kubeadm non sono bloccati in /etc/pacman.conf (passo 3 di docs/setup.md)"
echo "Pronto: $NAME, $IP, Kubernetes $(kubelet --version | awk '{print $2}')"
