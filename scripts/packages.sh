#!/usr/bin/env bash
# Installa ciò che serve a un nodo su Arch, Debian, Ubuntu, Fedora e derivate. Si può rilanciare.
# Aggiunge i repository ufficiali di Kubernetes, CRI-O, Tailscale e Helm dove la distribuzione non basta.
set -euo pipefail
K8S=1.37       # la versione minore provata con questo repo. CRI-O segue la stessa numerazione
CRIO="https://download.opensuse.org/repositories/isv:/cri-o:/stable:/v$K8S"
fail() { echo "ERRORE: $*" >&2; exit 1; }
[[ $EUID -ne 0 ]] || fail "lancialo con il tuo utente, sudo lo chiede lo script"
. /etc/os-release

arch() {
  sudo pacman -Syu --needed linux-firmware kubeadm kubelet kubectl crictl cri-o cni-plugins tailscale podman helm git openssh openssl jq curl diffutils
}

apt_repo() { # nome chiave riga
  curl -fsSL "$2" | sudo gpg --dearmor --yes -o "/etc/apt/keyrings/$1.gpg"
  sudo chmod 644 "/etc/apt/keyrings/$1.gpg"
  echo "deb [signed-by=/etc/apt/keyrings/$1.gpg] $3" | sudo tee "/etc/apt/sources.list.d/$1.list" >/dev/null
}

debian() {
  local base=debian name="${DEBIAN_CODENAME:-${VERSION_CODENAME:-}}"
  [[ "$ID" != ubuntu && -z "${UBUNTU_CODENAME:-}" ]] || { base=ubuntu; name="${UBUNTU_CODENAME:-$VERSION_CODENAME}"; }
  sudo apt-get update -q
  sudo apt-get install -qy ca-certificates curl gpg
  sudo install -d -m 755 /etc/apt/keyrings
  apt_repo kubernetes "https://pkgs.k8s.io/core:/stable:/v$K8S/deb/Release.key" "https://pkgs.k8s.io/core:/stable:/v$K8S/deb/ /"
  apt_repo cri-o "$CRIO/deb/Release.key" "$CRIO/deb/ /"
  apt_repo tailscale "https://pkgs.tailscale.com/stable/$base/$name.asc" "https://pkgs.tailscale.com/stable/$base $name main"
  apt_repo helm https://packages.buildkite.com/helm-linux/helm-debian/gpgkey "https://packages.buildkite.com/helm-linux/helm-debian/any/ any main"
  sudo apt-get update -q
  sudo apt-get install -qy kubeadm kubelet kubectl kubernetes-cni cri-tools cri-o tailscale podman helm git openssh-client openssl jq iproute2 kmod procps
}

fedora() {
  sudo tee /etc/yum.repos.d/kubernetes.repo >/dev/null <<REPO
[kubernetes]
name=Kubernetes $K8S
baseurl=https://pkgs.k8s.io/core:/stable:/v$K8S/rpm/
enabled=1
gpgcheck=1
gpgkey=https://pkgs.k8s.io/core:/stable:/v$K8S/rpm/repodata/repomd.xml.key

[cri-o]
name=CRI-O $K8S
baseurl=$CRIO/rpm/
enabled=1
gpgcheck=1
gpgkey=$CRIO/rpm/repodata/repomd.xml.key
REPO
  sudo curl -fsSL -o /etc/yum.repos.d/tailscale.repo https://pkgs.tailscale.com/stable/fedora/tailscale.repo
  sudo dnf install -y kubeadm kubelet kubectl kubernetes-cni cri-tools cri-o tailscale podman helm git openssh-clients openssl jq curl iproute kmod diffutils procps-ng
}

case " $ID ${ID_LIKE:-} " in
  *" arch "*) arch ;;
  *" debian "* | *" ubuntu "*) debian ;;
  *" fedora "*) fedora ;;
  *) fail "non conosco ${PRETTY_NAME:-$ID}. Installa kubeadm, kubelet e kubectl e CRI-O $K8S, i plugin CNI in /opt/cni/bin, tailscale, podman, helm, git, openssl e jq, poi continua la guida" ;;
esac
sudo systemctl enable -q --now tailscaled

[[ -e /dev/kfd ]] || echo "ATTENZIONE: manca /dev/kfd. Riavvia; se manca ancora serve un kernel più recente, o il firmware della GPU"
echo "Pronto: ${PRETTY_NAME:-$ID}, $(kubelet --version), $(crio --version | awk 'NR==1{print "CRI-O", $3}')"
