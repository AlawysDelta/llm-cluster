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
for c in kubeadm kubelet kubectl crio tailscale; do command -v "$c" >/dev/null || fail "manca $c (passo 3 di docs/setup.md)"; done
IP=$(tailscale ip -4 2>/dev/null | head -1) || true
[[ "$IP" == 100.* ]] || fail "Tailscale non è collegato: sudo tailscale up"
ETCD=/etc/kubernetes/manifests/etcd.yaml
! sudo test -e $ETCD || sudo grep -qF "https://$IP:2379" $ETCD ||
  fail "l'IP Tailscale è cambiato: ora è $IP, il cluster usa $(sudo grep -oE 'advertise-client-urls=https://[0-9.]+' $ETCD | cut -d/ -f3). Adatta il cluster con ./scripts/change-ip.sh, oppure rimetti il vecchio nella console di Tailscale"
[[ ! -e /usr/local/bin/k3s ]] || fail "k3s è ancora installato: /usr/local/bin/k3s-uninstall.sh"
for s in docker firewalld; do
  ! systemctl is-active -q "$s" || fail "$s è attivo e può bloccare il traffico dei pod: sudo systemctl disable --now $s"
done
# su Ubuntu il servizio ufw risulta attivo anche a firewall spento
! command -v ufw >/dev/null || ! sudo ufw status | grep -q '^Status: active' || fail "ufw è attivo e può bloccare il traffico dei pod: sudo ufw disable"
! command -v getenforce >/dev/null || [[ "$(getenforce)" != Enforcing ]] ||
  fail "SELinux blocca i volumi dei pod. Rendilo permissivo: sudo setenforce 0; sudo sed -i 's/^SELINUX=enforcing/SELINUX=permissive/' /etc/selinux/config"
! pgrep -f 'containerd-shim.*k8s\.io' >/dev/null || fail "il cluster gira ancora con containerd: spegnilo prima (docs/setup.md, \"Da containerd a CRI-O\")"
PODMAN=/etc/cni/net.d/87-podman-bridge.conflist      # di Debian e Ubuntu: Podman non la usa più, CRI-O invece sì
OLD=$(sudo find /etc/cni/net.d -regex '.*\.\(conf\|conflist\|json\)' ! -name 10-flannel.conflist ! -path $PODMAN 2>/dev/null || true)
[[ -z "$OLD" ]] || fail "restano configurazioni di rete di un altro cluster, spostale altrove:"$'\n'"$OLD"

# --- File di sistema: i precedenti restano accanto, con una ~ in fondo ---
put() { # origine destinazione [permessi]
  sudo cmp -s "$1" "$2" || { sudo install -D -b -m "${3:-644}" "$1" "$2"; echo "scritto $2"; }
}
TMP=$(mktemp); trap 'rm -f "$TMP"' EXIT
fill() { sed "s/NODE_NAME/$NAME/g; s/NODE_IP/$IP/g; s/KUBE_VERSION/$(kubelet --version | awk '{print $2}')/" "$1" > "$TMP"; }
! sudo test -e $PODMAN || { sudo mv $PODMAN $PODMAN~; echo "messo da parte $PODMAN"; }
put node/crio.conf                /etc/crio/crio.conf.d/90-llm-cluster.conf
put node/tailscale-ready          /usr/local/sbin/tailscale-ready 755
put node/tailscale-ready.service  /etc/systemd/system/tailscale-ready.service
put node/kubelet-tailscale.conf   /etc/systemd/system/kubelet.service.d/20-tailscale.conf
put node/registries.conf          /etc/containers/registries.conf.d/llm-cluster.conf
put node/modules.conf             /etc/modules-load.d/llm-cluster.conf
put node/sysctl.conf              /etc/sysctl.d/99-llm-cluster.conf
fill node/kubelet.env; put "$TMP" /etc/kubernetes/llm-kubelet.env
[[ ! -d /etc/NetworkManager ]] || put node/networkmanager.conf /etc/NetworkManager/conf.d/kubernetes.conf
if systemctl is-active -q systemd-networkd && [[ -n "$(put node/networkd.conf /etc/systemd/networkd.conf.d/llm-cluster.conf)" ]]; then
  sudo systemctl restart systemd-networkd
fi
grep -qE "^$IP[[:space:]]+$NAME\$" /etc/hosts || {
  sudo sed -i "/^100\.[0-9.]*[[:space:]]\+$NAME\$/d" /etc/hosts      # un IP precedente
  echo "$IP $NAME" | sudo tee -a /etc/hosts >/dev/null
}
for f in config.yaml instance-config.yaml; do      # nodo già creato con containerd
  ! sudo grep -qs containerd.sock "/var/lib/kubelet/$f" || sudo sed -i 's|unix://.*containerd.sock|unix:///run/crio/crio.sock|' "/var/lib/kubelet/$f"
done

fill node/kubeadm.yaml
kubeadm config validate --config "$TMP" >/dev/null
put "$TMP" /etc/kubernetes/llm-cluster.yaml

# --- Servizi ---
sudo modprobe -a overlay br_netfilter
sudo sysctl -q -p /etc/sysctl.d/99-llm-cluster.conf
sudo systemctl daemon-reload
! systemctl is-active -q NetworkManager || sudo systemctl reload NetworkManager
sudo systemctl enable -q --now tailscale-ready crio
sudo systemctl restart crio                # rilegge la configurazione; i container accesi restano accesi
sudo systemctl enable -q kubelet

# altrove il repository di Kubernetes contiene una sola versione minore
! command -v pacman-conf >/dev/null || pacman-conf IgnorePkg | grep -qx kubelet ||
  echo "ATTENZIONE: kubelet e kubeadm non sono bloccati in /etc/pacman.conf (passo 3 di docs/setup.md)"
echo "Pronto: $NAME, $IP, Kubernetes $(kubelet --version | awk '{print $2}')"
