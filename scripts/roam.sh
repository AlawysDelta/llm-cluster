#!/usr/bin/env bash
# Pi Roam: app web con agenti che lavorano solo dentro il loro pod.
# Uso: ./scripts/roam.sh prepara             chiavi e immagine (la prima volta e a ogni nuova versione)
#      ./scripts/roam.sh apri                apre l'accesso su http://localhost:8799 e scrive il link per entrare
#      ./scripts/roam.sh tunnel              salva il token del tunnel Cloudflare e lo accende
#      ./scripts/roam.sh tunnel spegni       toglie il token: Roam non è più raggiungibile da Internet
#      ./scripts/roam.sh copie               elenca le copie dei dati
#      ./scripts/roam.sh ripristina <copia>  rimette i dati di una copia; quelli attuali restano in una cartella a parte
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "ERRORE: $*" >&2; exit 1; }
k() { kubectl -n roam "$@"; }
REGISTRY=10.43.0.50:5000
IMAGE=$(sed -n 's/.*image: &image \(.*\)/\1/p' platform/roam/roam.yaml)

case "${1:-}" in
prepara)
  kubectl create namespace roam --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  if ! k get secret roam >/dev/null 2>&1; then
    k create secret generic roam \
      --from-file=api-key=<(kubectl -n llm get secret qwen4-api-key -o jsonpath='{.data.api-key}' | base64 -d) \
      --from-file=rsyncd.secrets=<(echo "roam:$(openssl rand -hex 32)")
  fi
  curl -sf -m 5 -o /dev/null "http://$REGISTRY/v2/" || fail "il registry non risponde: kubectl -n registry get pods"
  VERSION=${IMAGE##*:}                         # versione di Roam, trattino, numero della nostra immagine
  podman build --build-arg PI_ROAM="${VERSION%-*}" -t "$IMAGE" images/roam
  podman push --tls-verify=false "$IMAGE" "$REGISTRY/${IMAGE#*/}"
  ;;
apri)
  k wait --for=condition=Ready pod -l app=roam --timeout=60s >/dev/null || fail "Roam non è pronto: kubectl -n roam get pods"
  echo "Apri questo link (vale una volta sola), poi lascia aperto questo terminale:"
  k exec deploy/roam -c roam -- /usr/local/bin/pi-roam | grep -oE 'http://127\.0\.0\.1:8799/[A-Za-z0-9_/#.-]+' | sed 's/127\.0\.0\.1/localhost/' | head -1
  k port-forward deploy/roam 8799 >/dev/null
  ;;
tunnel)
  if [ "${2:-}" = spegni ]; then
    k delete secret cloudflared --ignore-not-found
    echo "Il tunnel si chiude entro un paio di minuti. Per chiuderlo subito: kubectl -n roam rollout restart deploy/roam"
    exit
  fi
  read -rsp "Incolla il token del tunnel (non si vede) e premi Invio: " TOKEN; echo
  TOKEN=${TOKEN##* }                           # va bene anche il comando intero copiato da Cloudflare
  [[ "$TOKEN" =~ ^eyJ[A-Za-z0-9+/=_-]{60,}$ ]] || fail "non sembra un token di Cloudflare: inizia con eyJ"
  k delete secret cloudflared --ignore-not-found >/dev/null
  k create secret generic cloudflared --from-file=token=<(printf %s "$TOKEN")
  echo "Aspetto che il tunnel si colleghi, fino a 3 minuti..."
  SINCE=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  for _ in $(seq 60); do
    LOG=$(k logs deploy/roam -c tunnel --since-time="$SINCE" 2>/dev/null || true)
    if grep -q 'Registered tunnel connection' <<<"$LOG"; then echo "Tunnel collegato."; exit; fi
    sleep 3
  done
  fail "il tunnel non si collega: kubectl -n roam logs deploy/roam -c tunnel"
  ;;
copie) k exec deploy/roam-backup -- sh -c 'cd /backup && du -sh copia-*' ;;
ripristina)
  COPY="${2:-}"; [[ "$COPY" =~ ^copia-[0-9TZ]+$ ]] || fail "quale copia? ./scripts/roam.sh copie"
  k exec deploy/roam-backup -- test -d "/backup/$COPY" || fail "$COPY non esiste"
  k scale deploy/roam --replicas=0
  k wait --for=delete pod -l app=roam --timeout=90s
  trap 'k delete pod roam-ripristino --ignore-not-found --wait=false >/dev/null; k scale deploy/roam --replicas=1' EXIT
  k apply -f - <<POD
apiVersion: v1
kind: Pod
metadata: { name: roam-ripristino }
spec:
  restartPolicy: Never
  automountServiceAccountToken: false
  nodeSelector: { kubernetes.io/hostname: llm-1 }
  enableServiceLinks: false
  securityContext: { runAsUser: 1000, runAsGroup: 1000, seccompProfile: { type: RuntimeDefault } }
  containers:
    - name: sh
      image: "$IMAGE"
      command: [/usr/bin/sleep, "3600"]
      env: [{ name: PATH, value: "/usr/bin:/bin" }, { name: HOME, value: /nonexistent }]   # non eseguire nulla dalla home
      securityContext: { allowPrivilegeEscalation: false, capabilities: { drop: [ALL] } }
      volumeMounts: [{ name: home, mountPath: /home/node }]
  volumes:
    - { name: home, persistentVolumeClaim: { claimName: roam-home } }
POD
  k wait --for=condition=Ready pod/roam-ripristino --timeout=90s
  OLD="prima-del-ripristino-$(date +%Y%m%d-%H%M%S)"
  k exec roam-ripristino -- /bin/bash -O dotglob -O nullglob -O extglob -c "cd /home/node && mkdir '$OLD' && set -- !(prima-del-ripristino-*) && { [ \$# = 0 ] || mv -- \"\$@\" '$OLD'/; }"
  k exec deploy/roam-backup -- tar -C "/backup/$COPY" --exclude=./.copia-del -cf - . | k exec -i roam-ripristino -- /usr/bin/tar -C /home/node --no-overwrite-dir -xpf -
  echo "Ripristinata $COPY. I dati di prima sono in ~/$OLD, dentro il pod: cancellali quando non servono più."
  ;;
*) sed -n '3,8s/^# *//p' "$0" >&2; exit 1 ;;
esac
