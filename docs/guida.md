# Cluster k3s in due case per llama.cpp, con Flannel e Argo CD

Porta due PC fisici in due abitazioni diverse, con Arch, GNOME, 32 GB di RAM e una RX 9070 XT ciascuno a formare un cluster k3s con Tailscale come rete tra le case e Flannel come CNI. Argo CD installa il resto da Git, llama.cpp compreso.

> Guida scritta il 21/12/2026 dalla documentazione dei progetti e dai manifest di `AlawysDelta/lab`, non provata su questo hardware. Ogni passo ha una **Verifica**: non proseguire finché non passa.

## Risultato finale

| Nodo | Dove | Ruolo | IP Tailscale (esempio) | GPU |
|---|---|---|---|---|
| `llm-1` | casa A | server k3s + carichi | `100.64.0.11` | 1x 9070 XT |
| `llm-2` | casa B | agent k3s | `100.64.0.12` | 1x 9070 XT |

Sostituisci ovunque i due IP con quelli reali, che ottieni al passo 4.

| Componente | Scelta |
|---|---|
| Rete tra le due case | Tailscale |
| Rete dei pod e servizi | Flannel e kube-proxy, già inclusi in k3s |
| Ingresso | NodePort `30080` su entrambi i nodi, raggiungibile via Tailscale |
| Routing sticky delle sessioni | Envoy Gateway, un'istanza per nodo |
| Installazione e modifiche | Argo CD, dal repo `llm-cluster` |
| Metriche | Prometheus e Grafana ridotti, su `llm-2` |

```text
        casa A                                      casa B
  llm-1 (server k3s)  <==== Tailscale ====>  llm-2 (agent k3s)
  Envoy :30080                               Envoy :30080
  llama-0 / GPU                              llama-1 / GPU
        ^                                          ^
        +------- client con Tailscale -------------+
```

## Cosa comporta avere i nodi in due case

**Tailscale non è una vera LAN.** Collega i dispositivi a livello IP (L3), non Ethernet (L2). Broadcast e ARP non passano, quindi un IP condiviso, spostabile da un nodo all'altro, non funzionerebbe tra le due case. Per questo si entra dalla porta `30080` di uno qualsiasi dei nodi.

**Le prestazioni del modello non ne risentono.** Ogni GPU ha il modello intero: tra le case viaggiano solo testo e traffico di controllo. Se la sessione è assegnata alla GPU dell'altra casa, aggiungi la latenza tra le due linee, non un rallentamento della generazione. Non dividere invece un modello tra le due GPU: lì la latenza peserebbe a ogni token.

**Cosa succede se cade qualcosa**

| Evento | Effetto |
|---|---|
| Casa B offline | `llm-1` serve tutto. Le sessioni di `llm-2` si spostano e ricalcolano il primo prompt. Le metriche si fermano |
| Casa A offline | `llm-2` dovrebbe continuare a servire con la configurazione già caricata, ma il cluster non è gestibile. Se nel frattempo `llm-2` si riavvia, i suoi pod non ripartono finché non torna `llm-1` |
| Tailscale fermo su un nodo | Come se quella casa fosse offline |

Il failover dell'indirizzo non è automatico: se il nodo che usi non risponde, il client deve passare all'altro.

**Non aggiungere un terzo server in un'altra casa per avere alta disponibilità.** k3s non supporta etcd integrato con i server su reti diverse: i server vanno tenuti nello stesso posto.

**Il nodo lontano va gestito da remoto.**

- Fai **tutta la guida con i due PC nella stessa casa**, poi sposta `llm-2`. Gli IP Tailscale non cambiano, quindi non c'è nulla da riconfigurare.
- Se il disco è cifrato con LUKS, a ogni riavvio qualcuno deve inserire la password sul posto.
- Chi ha accesso fisico al PC può arrivare ai dati e alle credenziali del cluster.

**L'alternativa più semplice** sono due k3s indipendenti, uno per casa, scegliendo a mano quale usare. Perdi indirizzo e gestione unici, ma nessuna casa dipende dall'altra. Se dopo qualche settimana il collegamento risulta instabile, è la strada che consiglio.

## Cosa arriva dal lab e cosa no

| Dal lab | Scelta | Motivo |
|---|---|---|
| Argo CD, app of apps, sync wave | **Sì** | Ricostruisci tutto da Git. Tolti Keycloak, HTTPS e CA |
| Secret creati dallo script | **Sì** | Nessuna password in Git, senza un componente in più |
| Prometheus e Grafana | **Sì, ridotti** | Token/s, code, GPU e VRAM in una dashboard |
| Loki, Tempo, OpenTelemetry | No | Più di 1 GB per due pod: bastano `kubectl logs` e i log di Envoy |
| Argo Rollouts | No | Un canary vuole una GPU libera. Si usa `partition` dello StatefulSet |
| Keycloak e PostgreSQL | No | Circa 1,5 GB. Bastano Tailscale e la API key |
| cert-manager e trust-manager | No | Tailscale cifra già il traffico |
| Cilium e Hubble | No | Più semplice Flannel su Tailscale. I log di Envoy mostrano già chi serve cosa |
| Headlamp, registry, metrics-server, local-path | No | I primi due non servono, gli ultimi due sono già in k3s |

Richieste di memoria aggiuntive: circa 0,7 GB su `llm-1` per Argo CD e circa 0,8 GB su `llm-2` per le metriche.

## Prerequisiti

- Se avevi già installato k3s con Cilium, disinstallalo e riavvia i nodi prima di iniziare.
- Un repo GitHub nuovo e privato, per esempio `llm-cluster`, separato dal lab.
- Accesso `sudo` su entrambi i nodi e connessione via cavo al router di casa.
- Un account Tailscale, lo stesso per tutti i dispositivi.
- Le due LAN domestiche possono anche usare la stessa sottorete (per esempio entrambe `192.168.1.0/24`), perché il cluster usa solo gli IP Tailscale. Non devono però usare `10.42.0.0/16` o `10.43.0.0/16`, riservate a pod e servizi.
- Almeno 100 GB liberi su NVMe per nodo (il modello Q3 pesa circa 31 GB).
- Se un nodo ospita anche delle VM, la loro RAM si somma a quella di GNOME e del modello: spegnile o rivedi i valori del passo 7.

---

## Passo 1. BIOS (entrambi i nodi)

1. Attiva **Above 4G Decoding** e **Resizable BAR**.
2. Se la CPU ha una iGPU, scegli:
   - **Monitor sulla iGPU:** lascia più VRAM al modello, ma il cluster potrebbe contare due GPU (vedi passo 9).
   - **iGPU disattivata:** più semplice, ma GNOME usa 1-2 GB della 9070 XT.
3. Attiva l'accensione automatica al ritorno della corrente. Per il nodo lontano è quasi indispensabile.

Se non hai preferenze, disattiva la iGPU.

## Passo 2. Sistema e driver (entrambi i nodi)

```bash
sudo pacman -Syu
sudo pacman -S --needed linux-firmware vulkan-radeon vulkan-tools nvtop curl pciutils
sudo reboot
```

Il riavvio serve: dopo un aggiornamento del kernel Arch rimuove i moduli di quello in uso, e k3s può non riuscire a caricare quelli di rete.

Non serve installare ROCm sull'host: le librerie stanno nell'immagine del container.

**Verifica**

```bash
lspci -k | grep -EA3 'VGA|Display'      # Kernel driver in use: amdgpu
ls -l /dev/kfd /dev/dri/renderD*        # un renderD per ogni GPU
vulkaninfo --summary | grep deviceName  # RX 9070 XT (RADV GFX1201)
cat /sys/class/drm/card*/device/mem_info_vram_total   # circa 17 miliardi di byte
```

## Passo 3. Nome e ora (entrambi i nodi)

Non serve un IP fisso in casa: il cluster usa quello di Tailscale, che resta stabile.

```bash
sudo hostnamectl set-hostname llm-1    # llm-2 sull'altro nodo
sudo timedatectl set-ntp true

# NetworkManager non deve toccare le interfacce di cluster e VPN
sudo tee /etc/NetworkManager/conf.d/k3s.conf >/dev/null <<'EOF'
[keyfile]
unmanaged-devices=interface-name:cni0;interface-name:flannel*;interface-name:veth*;interface-name:tailscale0
EOF
sudo systemctl reload NetworkManager
```

**Verifica**

```bash
hostname
timedatectl | grep synchronized    # yes
```

## Passo 4. Rete tra le case con Tailscale (entrambi i nodi)

### 4.1 Installazione e accesso

```bash
sudo pacman -S --needed tailscale iperf3
sudo systemctl enable --now tailscaled
sudo tailscale up --hostname="$(hostname)" --accept-dns=false --accept-routes=false
```

Apri il link mostrato e accedi. Le due opzioni evitano che Tailscale cambi il DNS dei nodi, usato anche dal cluster, e che accetti rotte annunciate da altri dispositivi.

Nella [console di Tailscale](https://login.tailscale.com/admin/machines), per **entrambi** i nodi, scegli **Disable key expiry** dal menu del dispositivo. Di default la chiave scade dopo 180 giorni, e in quel momento il nodo uscirebbe dal cluster.

Leggi l'IP di ogni nodo e usalo al posto di quelli di esempio in tutta la guida:

```bash
tailscale ip -4
```

Poi, su **entrambi**:

```bash
printf '100.64.0.11 llm-1\n100.64.0.12 llm-2\n' | sudo tee -a /etc/hosts
```

### 4.2 Accesso remoto

Attivalo prima di spostare `llm-2`, altrimenti non potrai più gestirlo:

```bash
sudo tailscale set --ssh
```

### 4.3 Avvio ordinato con k3s

k3s deve partire quando l'IP di Tailscale esiste già, e ripartire insieme a Tailscale, perché la rete di Flannel si appoggia a `tailscale0`. Una regola di routing impedisce inoltre a Tailscale di cercare l'altro nodo passando dalla rete dei pod, che a sua volta passa da Tailscale.

```bash
sudo tee /usr/local/sbin/tailscale-ready >/dev/null <<'EOF'
#!/bin/sh
set -eu
# attende l'IP di Tailscale, massimo 2 minuti
n=0
until ip -4 addr show dev tailscale0 2>/dev/null | grep -q 'inet 100'; do
  n=$((n+1)); [ "$n" -le 60 ] || exit 1; sleep 2
done
while ip -4 rule del priority 5204 2>/dev/null; do :; done
# niente trasporto Tailscale dentro la rete dei pod
ip -4 rule add priority 5204 iif lo to 10.42.0.0/16 ipproto udp sport 41641 dport 41641 prohibit
EOF
sudo chmod 755 /usr/local/sbin/tailscale-ready

sudo tee /etc/systemd/system/tailscale-ready.service >/dev/null <<'EOF'
[Unit]
Description=Attende Tailscale e prepara il routing per k3s
Wants=tailscaled.service
After=tailscaled.service
PartOf=tailscaled.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/tailscale-ready

[Install]
WantedBy=multi-user.target
EOF

for S in k3s k3s-agent; do
  sudo mkdir -p /etc/systemd/system/$S.service.d
  sudo tee /etc/systemd/system/$S.service.d/tailscale.conf >/dev/null <<'EOF'
[Unit]
Wants=tailscale-ready.service
After=tailscaled.service tailscale-ready.service
PartOf=tailscaled.service
EOF
done

sudo systemctl daemon-reload
sudo systemctl enable --now tailscale-ready
```

### 4.4 Verifica

Da `llm-1`:

```bash
tailscale status
tailscale ping llm-2                       # deve finire con "via <IP>:<porta>"
ping -c3 -M do -s 1252 100.64.0.12         # 1280 byte, senza frammentazione
ip -4 rule show | grep '^5204'             # una regola
```

Per la banda: `iperf3 -s` su `llm-2`, poi `iperf3 -c 100.64.0.12` da `llm-1`.

**Se `tailscale ping` mostra solo `via DERP`**, i nodi passano da un server intermedio: il traffico resta cifrato, ma è più lento e meno stabile. Ripeti questa prova dopo aver spostato `llm-2`, perché dipende dai router delle due case. Per ottenere un collegamento diretto, in una delle due case attiva UPnP oppure inoltra la porta UDP `41641` verso il nodo. Se la linea è sotto CGNAT, fallo nell'altra casa. Controlla con `tailscale netcheck`.

## Passo 5. Niente sospensione (entrambi i nodi)

Se GNOME sospende il PC, il nodo va in `NotReady` e, se è quello lontano, non puoi riaccenderlo da remoto.

```bash
sudo systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target

# senza sudo, con il tuo utente GNOME
gsettings set org.gnome.settings-daemon.plugins.power sleep-inactive-ac-type 'nothing'
```

Lo spegnimento dello schermo può restare attivo.

**Verifica**

```bash
systemctl is-enabled suspend.target    # masked
```

## Passo 6. Disco e firewall (entrambi i nodi)

### Disco

I volumi di k3s finiscono in `/var/lib/rancher/k3s/storage`. Deve stare su NVMe, perché Qwen4 legge una tabella dal disco mentre genera.

```bash
sudo mkdir -p /var/lib/rancher/k3s/storage
df -hT /var/lib/rancher
lsblk -d -o NAME,ROTA,TRAN,SIZE    # ROTA 0 e TRAN nvme
```

Solo se il filesystem è **btrfs**, disattiva copy-on-write e compressione per i nuovi file:

```bash
sudo chattr +C /var/lib/rancher/k3s/storage
```

### Firewall

```bash
systemctl is-active ufw firewalld
```

Se sono entrambi `inactive`, passa oltre. Altrimenti il traffico del cluster va permesso **solo** sull'interfaccia Tailscale:

| Porta | Dove | Uso |
|---|---|---|
| 6443/tcp | `llm-1` | API Kubernetes |
| 8472/udp | entrambi | rete dei pod (Flannel VXLAN) |
| 10250/tcp | entrambi | kubelet |
| 30080/tcp | entrambi | Gateway |
| 41641/udp | entrambi, dalla LAN | collegamento diretto di Tailscale |

Con **ufw**:

```bash
sudo ufw allow in on tailscale0
sudo ufw allow 41641/udp
sudo ufw allow from 10.42.0.0/16 to any
sudo ufw allow from 10.43.0.0/16 to any
```

Con **firewalld**, la documentazione di k3s consiglia di disattivarlo. Fallo solo se il PC è dietro un router che non espone porte su Internet.

Non aprire mai sui router di casa le porte del cluster: l'unica che può servire è la `41641/udp` di Tailscale.

## Passo 7. k3s su `llm-1`

Scrivi la configurazione **prima** di installare:

```bash
sudo mkdir -p /etc/rancher/k3s
sudo tee /etc/rancher/k3s/config.yaml >/dev/null <<'EOF'
node-name: llm-1
node-ip: 100.64.0.11
advertise-address: 100.64.0.11
tls-san:
  - 100.64.0.11
  - llm-1
flannel-iface: tailscale0
kube-proxy-arg:
  - "nodeport-addresses=100.64.0.0/10"
disable:
  - traefik
  - servicelb
  - gateway-api-crd
kubelet-arg:
  - "system-reserved=cpu=1,memory=6Gi"
  - "eviction-hard=memory.available<1Gi,imagefs.available<5%,nodefs.available<5%"
EOF
```

- **`node-ip`, `advertise-address`**: fanno passare da Tailscale tutto il traffico del cluster.
- **`flannel-iface`**: la rete dei pod passa da Tailscale. Flannel ricava da lì anche l'MTU corretto (1230).
- **`nodeport-addresses`**: la porta `30080` risponde solo sull'IP Tailscale, non sulla LAN di casa.
- **`disable`**: si entra da NodePort, quindi ServiceLB non serve, e il routing lo fa Envoy Gateway, che installa le proprie CRD Gateway API. Lasciando anche quelle di k3s andrebbero in conflitto.
- **`system-reserved`**: tiene 6 GB fuori dalla portata dello scheduler, per GNOME e browser. Ai pod restano circa 24 GB.
- **`eviction-hard`**: sostituisce tutte le soglie predefinite, perciò include anche quelle del disco.
- **Swap/zram**: puoi lasciarlo attivo, k3s lo tollera.

Installa, dopo aver letto lo script:

```bash
curl -sfL https://get.k3s.io -o k3s-install.sh
less k3s-install.sh
INSTALL_K3S_CHANNEL=stable sh k3s-install.sh
```

Configura `kubectl` e `helm` per il tuo utente:

```bash
sudo pacman -S --needed kubectl helm
mkdir -p ~/.kube
sudo install -m 600 -o "$USER" -g "$(id -gn)" /etc/rancher/k3s/k3s.yaml ~/.kube/config
echo 'export KUBECONFIG=~/.kube/config' >> ~/.bashrc
export KUBECONFIG=~/.kube/config
```

**Verifica**

```bash
kubectl get nodes -o wide  # llm-1 Ready, INTERNAL-IP 100.x
kubectl get pods -A        # coredns, local-path-provisioner e metrics-server Running
ip -d link show flannel.1  # mtu 1230, dev tailscale0
kubectl get node llm-1 -o jsonpath='{.status.allocatable.memory}{"\n"}'
```

Controlla poi che la versione di Kubernetes sia compatibile con Envoy Gateway: <https://gateway.envoyproxy.io/news/releases/matrix/>. Se non lo è, reinstalla con `INSTALL_K3S_VERSION=<versione>`.

## Passo 8. k3s su `llm-2`

Su `llm-1`, leggi versione e token. Il token dà accesso al cluster: trattalo come una password.

```bash
k3s --version | head -1
sudo cat /var/lib/rancher/k3s/server/node-token
```

Su `llm-2`:

```bash
sudo mkdir -p /etc/rancher/k3s
sudo tee /etc/rancher/k3s/config.yaml >/dev/null <<'EOF'
node-name: llm-2
node-ip: 100.64.0.12
flannel-iface: tailscale0
kube-proxy-arg:
  - "nodeport-addresses=100.64.0.0/10"
kubelet-arg:
  - "system-reserved=cpu=1,memory=6Gi"
  - "eviction-hard=memory.available<1Gi,imagefs.available<5%,nodefs.available<5%"
EOF

# incolla il token, Invio, poi Ctrl+D
sudo install -m 600 /dev/stdin /etc/rancher/k3s/agent-token

curl -sfL https://get.k3s.io -o k3s-install.sh
export INSTALL_K3S_VERSION='<stessa versione di llm-1, es. v1.xx.y+k3s1>'
export K3S_URL=https://100.64.0.11:6443
export K3S_TOKEN_FILE=/etc/rancher/k3s/agent-token
sh k3s-install.sh
```

**Verifica** (da `llm-1`, come tutti i comandi da qui in poi)

```bash
kubectl get nodes -o wide    # due nodi Ready, stessa versione, INTERNAL-IP 100.x
```

Verifica anche la rete tra i nodi, con un file grande per far emergere eventuali problemi di MTU:

```bash
kubectl run web --image=nginx:alpine \
  --overrides='{"spec":{"nodeSelector":{"kubernetes.io/hostname":"llm-2"}}}'
kubectl wait --for=condition=Ready pod/web --timeout=120s
kubectl exec web -- dd if=/dev/zero of=/usr/share/nginx/html/big bs=1M count=20
IP=$(kubectl get pod web -o jsonpath='{.status.podIP}')
kubectl run client --rm -it --restart=Never --image=busybox \
  --overrides='{"spec":{"nodeSelector":{"kubernetes.io/hostname":"llm-1"}}}' \
  -- wget -O /dev/null -T 20 "http://$IP/big"
kubectl delete pod web
```

Il download deve arrivare al 100%. Se non parte, controlla Tailscale e la porta 8472/udp. Se parte e si blocca, è un problema di MTU.

## Passo 9. Il resto da Git, con Argo CD

Scompatta `llm-cluster.zip` su `llm-1` ed entra nella cartella.

### 9.1 Repo e chiave di sola lettura

```bash
git init -b main
./scripts/set-repo.sh git@github.com:<utente>/llm-cluster.git
git add -A && git commit -m "Cluster LLM"
git remote add origin git@github.com:<utente>/llm-cluster.git
git push -u origin main

ssh-keygen -t ed25519 -N '' -C argocd-llm -f ~/.ssh/argocd_llm
cat ~/.ssh/argocd_llm.pub
```

Aggiungi la chiave pubblica su GitHub: repo → **Settings** → **Deploy keys** → **Add deploy key**, lasciando disattivato *Allow write access*. Non riusare la chiave del lab: GitHub accetta una deploy key per un solo repo.

### 9.2 Avvio

```bash
./scripts/bootstrap.sh
kubectl -n argocd get applications -w
```

Lo script crea i Secret, installa Argo CD e gli affida il resto. Attendi `Synced` e `Healthy` per tutte le Application **tranne `llama`**, che resta `OutOfSync`: la avvii tu al passo 10.

### 9.3 Verifica delle GPU

```bash
kubectl get nodes -o custom-columns='NODO:.metadata.name,GPU:.status.allocatable.amd\.com/gpu'    # 1 per nodo
```

Se vedi `2`, viene contata anche la iGPU e llama.cpp potrebbe finirci sopra: disattivala dal BIOS. Se vedi `<none>`, vai ai problemi comuni.

Poi prova la scheda dentro un container:

```bash
for N in llm-1 llm-2; do
kubectl apply -f - <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: gpu-test-$N
spec:
  restartPolicy: Never
  nodeSelector:
    kubernetes.io/hostname: $N
  containers:
  - name: test
    image: ghcr.io/ggml-org/llama.cpp:server-vulkan
    args: ["--list-devices"]
    resources:
      limits:
        amd.com/gpu: 1
EOF
done

kubectl get pods -w    # attendi Completed su entrambi, poi Ctrl+C
kubectl logs gpu-test-llm-1
kubectl logs gpu-test-llm-2
kubectl delete pod gpu-test-llm-1 gpu-test-llm-2    # libera le GPU per il modello
```

Ogni log deve mostrare la RX 9070 XT con circa 16 GB. Se vedi solo `llvmpipe` o nessun dispositivo, la GPU non arriva al container.

### 9.4 Verifica del Gateway

```bash
kubectl get gateway -n llm    # PROGRAMMED True
kubectl get pods -n envoy-gateway-system -o wide    # un proxy envoy su ogni nodo
```

Da **un altro dispositivo con Tailscale attivo**:

```bash
curl -i http://100.64.0.11:30080    # 404: corretto, manca ancora il modello
curl -i http://100.64.0.12:30080    # 404
```

## Passo 10. Avviare il modello

Completa prima la checklist qui sotto. Poi apri Argo CD:

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
kubectl -n argocd port-forward svc/argocd-server 8080:443    # https://localhost:8080, utente admin
```

Apri l'Application `llama` e premi **Sync**. Il primo avvio scarica circa 31 GB in ogni casa:

```bash
kubectl -n llm get pods -w
kubectl -n llm logs -f llama-0
```

### Verifica dello sticky

```bash
KEY=$(kubectl -n llm get secret llama-api-key -o jsonpath='{.data.api-key}' | base64 -d)
for S in chat-a chat-b chat-c chat-d; do for i in 1 2; do
  curl -s http://100.64.0.11:30080/v1/chat/completions \
    -H "Authorization: Bearer $KEY" -H "x-session-id: $S" -H 'Content-Type: application/json' \
    -d '{"messages":[{"role":"user","content":"Rispondi solo: ok"}],"max_tokens":16}' >/dev/null
done; done

kubectl -n llm get pods -o wide    # IP di llama-0 e llama-1
kubectl -n envoy-gateway-system logs -l app.kubernetes.io/name=envoy -c envoy --tail=50 | grep chat-
```

Ogni sessione deve avere sempre lo stesso `upstream`. Con poche sessioni è possibile che finiscano tutte sulla stessa GPU: l'hash distribuisce bene solo quando sono molte.

### Dashboard

```bash
kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo
kubectl -n monitoring port-forward svc/monitoring-grafana 3000:80    # http://localhost:3000, utente admin
```

La dashboard **llama.cpp e GPU** mostra token/s, code, uso della GPU, VRAM e RAM. **qwen4-engine** mostra quelle del motore: token/s, cache, bozze, code, VRAM e contesto.

**Sicurezza:** il traffico è cifrato da Tailscale e il modello richiede la API key. Se condividi la rete Tailscale con altri, limita comunque la porta `30080` nelle sue regole di accesso. I log di Envoy contengono gli ID di sessione, non i testi.

---

## Checklist prima di avviare il modello

- [ ] Scadenza della chiave Tailscale disattivata su entrambi
- [ ] `tailscale ping` diretto, non via DERP, con i PC nelle rispettive case
- [ ] Accesso SSH via Tailscale a `llm-2` funzionante
- [ ] Dopo un riavvio di prova, ogni nodo torna `Ready` da solo
- [ ] Due nodi `Ready`, stessa versione di k3s
- [ ] `amd.com/gpu: 1` su ogni nodo
- [ ] La 9070 XT compare nei log di `gpu-test` su entrambi
- [ ] Application di Argo CD `Healthy`, tranne `llama`
- [ ] Download da 20 MB tra pod su nodi diversi completato
- [ ] Sospensione `masked` su entrambi
- [ ] Almeno 60 GB liberi in `/var/lib/rancher`
- [ ] Porta `30080` raggiungibile su entrambi i nodi da un altro dispositivo Tailscale
- [ ] Con GNOME e browser aperti, almeno 18 GB in `available` con `free -h`

## Modificare la configurazione

Ogni modifica passa da Git: cambi un file, fai commit e push. Argo CD applica da solo tutto tranne `llama`, che aspetta il tuo **Sync** perché riavvia il modello.

**Provare una modifica su una sola GPU:** in `platform/llama/llama.yaml` imposta `partition: 1` insieme alla modifica. Si aggiorna solo `llama-1`. Se va bene, riporta `partition: 0`; altrimenti annulla il commit.

**Se cambi modello:** il volume da 50 GB non basta per due modelli Q3. Svuota prima la cartella `/models` del pod.

I volumi sono legati al nodo: `llama-0` e `llama-1` ripartono sempre dove hanno il modello.

## Manutenzione

Aggiorna un nodo alla volta:

```bash
kubectl drain llm-2 --ignore-daemonsets --delete-emptydir-data
# su llm-2: sudo pacman -Syu && sudo reboot
kubectl uncordon llm-2
```

Aspetta che il pod llama sia di nuovo `Ready` prima di passare a `llm-1`. Durante il riavvio di `llm-1` usa `llm-2:30080`. Aggiorna il nodo lontano solo quando qualcuno può intervenire sul posto. Se un kernel nuovo dà problemi con `amdgpu`, avere anche `linux-lts` installato e selezionabile dal bootloader ti evita di restare fermo.

## Problemi comuni

| Sintomo | Causa probabile | Cosa fare |
|---|---|---|
| GPU `<none>` | `/dev/kfd` assente o plugin fermo | Ripeti la verifica del passo 2, poi `kubectl get pods -n kube-system` e leggi i log del plugin |
| `llm-2` non si unisce | Token, Tailscale o ora non sincronizzata | `tailscale ping llm-1`, poi `journalctl -u k3s-agent -e` su `llm-2` |
| k3s non parte dopo `pacman -Syu` | Moduli del kernel in uso rimossi | Riavvia |
| Pod su nodi diversi non si parlano | `flannel.1` persa dopo un riavvio di Tailscale | `ip link show flannel.1`, poi `sudo systemctl restart k3s` (o `k3s-agent`) |
| Risposte piccole ok, trasferimenti bloccati | MTU | `ip link show flannel.1` deve dare 1230. Se è diverso, riavvia k3s e ricrea i pod |
| Nodo sparito dopo mesi | Chiave Tailscale scaduta | Riautentica e disattiva la scadenza (passo 4.1) |
| Lentezza o cadute frequenti | Collegamento via DERP | Vedi passo 4.4 |
| Application `Unknown` o errore sul repo | Deploy key o URL | Ripeti `./scripts/bootstrap.sh`, che controlla entrambi |
| Uno dei pod llama resta `Pending` | GPU occupata o non rilevata | `kubectl -n llm describe pod llama-1`; elimina eventuali pod `gpu-test` |
| Risposta 401 | Manca la API key | Aggiungi `Authorization: Bearer <chiave>` |
| Porta 30080 non risponde su un nodo | Manca Envoy su quel nodo | `kubectl get pods -n envoy-gateway-system -o wide` |
| Nodo `NotReady` quando non lo usi | PC sospeso | Rivedi il passo 5 |
| Pod llama `OOMKilled` | Limite di memoria troppo basso | Riduci `--cache-ram` o `--n-cpu-moe`, oppure alza il limite |

## Tornare indietro

**Attenzione:** la disinstallazione cancella il cluster e i volumi locali, modelli scaricati compresi.

```bash
/usr/local/bin/k3s-agent-uninstall.sh    # su llm-2, per primo
/usr/local/bin/k3s-uninstall.sh          # su llm-1

# su entrambi
sudo systemctl disable --now tailscale-ready
sudo rm -f /etc/systemd/system/tailscale-ready.service /usr/local/sbin/tailscale-ready
sudo rm -rf /etc/systemd/system/k3s.service.d /etc/systemd/system/k3s-agent.service.d
sudo systemctl daemon-reload
sudo systemctl unmask sleep.target suspend.target hibernate.target hybrid-sleep.target
sudo rm -f /etc/NetworkManager/conf.d/k3s.conf
sudo reboot    # elimina interfacce e regole di routing rimaste
```

Tailscale resta attivo, così non perdi l'accesso al nodo lontano. Per toglierlo: `sudo tailscale logout`.

## Riferimenti

- k3s, requisiti: <https://docs.k3s.io/installation/requirements>
- k3s, servizi di rete: <https://docs.k3s.io/networking/networking-services>
- k3s su reti distribuite: <https://docs.k3s.io/networking/distributed-multicloud>
- Tailscale, scadenza delle chiavi: <https://tailscale.com/kb/1028/key-expiry>
- AMD device plugin: <https://github.com/ROCm/k8s-device-plugin>
- Envoy Gateway con Argo CD: <https://gateway.envoyproxy.io/docs/install/install-argocd/>
- llama.cpp in Docker: <https://github.com/ggml-org/llama.cpp/blob/master/docs/docker.md>
