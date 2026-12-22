# Setup completo: qwen4-engine su Kubernetes

Da un PC Linux con una RX 9070 XT a un'API compatibile con OpenAI, raggiungibile da tutti i tuoi dispositivi Tailscale. Il cluster nasce con kubeadm e Argo CD installa il resto da questo repo.

La guida installa **un nodo**. Ci sono poi due varianti: una [versione leggera per i test locali](#versione-leggera-per-i-test-locali), senza Argo CD, Gateway e metriche, e l'aggiunta di un [secondo nodo](#aggiungere-il-secondo-nodo).

> **Cosa è stato provato** (22/12/2026). Su un PC Arch reale con un nodo: cluster completo con CRI-O e modello vero, passaggio da containerd, cambio di IP Tailscale, registry. In container, con containerd: preparazione del nodo fino al DNS su Debian 13, Ubuntu 24.04 e Fedora 43, e due nodi sulla stessa rete.
>
> **Non ancora provato:** CRI-O su Debian, Ubuntu e Fedora, un secondo nodo con CRI-O e il registry, due nodi in case diverse, l'aggiornamento di Kubernetes, il rinnovo dei certificati e la versione leggera.

## Cosa ottieni

```text
client Tailscale -> <IP Tailscale>:30080 -> Envoy Gateway -> qwen4-engine-0 -> RX 9070 XT
                                              (chat fissa sul suo pod con x-session-id)
```

| Parte | Scelta | Perché |
|---|---|---|
| Cluster | kubeadm, CRI-O | control plane e modello sullo stesso PC |
| Rete tra i nodi | Tailscale | nessuna porta aperta sul router |
| Rete dei pod | Flannel su `tailscale0` | Cilium e Tailscale marcano i pacchetti con gli stessi bit, e il [conflitto è ancora aperto](https://github.com/cilium/cilium/issues/36104) |
| kube-proxy e Flannel | nftables | usano tabelle proprie, separate da quelle di Tailscale |
| Volumi | local-path, in `/var/lib/local-path` | il modello sta sul disco del nodo |
| Immagine del motore | registry nel cluster | si costruisce una volta, i nodi la scaricano |
| Installazione | Argo CD | ogni modifica passa da Git |
| Metriche | Prometheus e Grafana ridotti | token/s, cache, code, GPU, VRAM e RAM |

**RAM:** il motore arriva a circa 11,5 GB, il resto dello stack a circa 2,5 GB. Su 32 GB ne restano circa 16 per il desktop.

## Prima di iniziare

- Un PC con RX 9070 XT, 32 GB di RAM e una CPU con AVX-512, per esempio un Ryzen 7000 o 9000.
- Arch, Debian 13, Ubuntu 24.04 o successivo, Fedora, o una derivata con systemd.
- Un kernel recente, perché la scheda è nuova: qui è provata con il 7.3. Per le Radeon AMD [indica](https://rocm.docs.amd.com/en/docs-10.2.0/compatibility/compatibility-matrix.html) il 7.0 su Ubuntu, cioè quello HWE sulla 24.04. Su Debian 13 prendilo dai backports.
- Circa 60 GB liberi su NVMe, 100 se conservi anche una copia dei pesi fuori dal cluster.
- Un account Tailscale e accesso a GitHub via SSH.
- Nessun altro Kubernetes sul PC. Se c'è k3s: `/usr/local/bin/k3s-uninstall.sh`, poi riavvia.

## 1. BIOS

1. Attiva **Above 4G Decoding** e **Resizable BAR**.
2. Lascia attiva la iGPU e, se puoi, collega lì il monitor: GNOME e browser occupano 2-4 GB di VRAM, che così restano al modello.
3. Attiva l'accensione automatica al ritorno della corrente, utile se il PC è lontano.

Se disattivi la iGPU, in `platform/qwen4-engine/qwen4-engine.yaml` metti `amd.com/gpu: 1`. Con la iGPU attiva serve `2`: ROCm deve poter aprire entrambe, anche se usa solo la 9070 XT.

## 2. I due repo

Installa git, se manca: `sudo pacman -S git`, `sudo apt install git` oppure `sudo dnf install git`. I due repo vanno uno accanto all'altro. Se li hai già, aggiornali con `git pull`.

```bash
cd ~
git clone git@github.com:AlawysDelta/llm-cluster.git
git clone git@github.com:AlawysDelta/qwen4-engine.git
```

## 3. Pacchetti

```bash
cd ~/llm-cluster
./scripts/packages.sh
```

Lo script riconosce la distribuzione e installa Kubernetes e CRI-O 1.37, Tailscale, Podman, Helm e il resto. Su Debian, Ubuntu e Fedora aggiunge i repository ufficiali che servono. Si può rilanciare.

ROCm non serve sul PC: le librerie sono nell'immagine del motore. Dal PC arriva solo il driver `amdgpu` del kernel.

**Solo su Arch, blocca la versione di Kubernetes.** In `/etc/pacman.conf`, sotto `[options]`:

```ini
IgnorePkg = kubeadm kubelet kubectl cri-o
```

Senza questa riga un normale `pacman -Syu` può portare il kubelet a una versione più nuova del control plane, combinazione non supportata. Sulle altre distribuzioni non serve: il repository contiene solo la 1.37. Envoy Gateway 1.10 [non supporta ancora la 1.38](https://gateway.envoyproxy.io/news/releases/matrix/). Come aggiornare è spiegato [più avanti](#aggiornare).

Riavvia, poi verifica:

```bash
sudo reboot
```

```bash
kubelet --version                       # v1.37.x
ls -l /dev/kfd /dev/dri/renderD*        # kfd e un renderD per ogni GPU
```

## 4. Tailscale

Se è già collegato, passa alla scadenza della chiave.

```bash
sudo systemctl enable --now tailscaled
sudo tailscale up --hostname=llm-1 --accept-dns=false --accept-routes=false
tailscale ip -4
```

Nella [console di Tailscale](https://login.tailscale.com/admin/machines) scegli **Disable key expiry** per questo PC. Altrimenti dopo 180 giorni esce dalla rete, e il cluster si ferma.

## 5. Niente sospensione

Un PC sospeso è un nodo spento.

```bash
sudo systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target
gsettings set org.gnome.settings-daemon.plugins.power sleep-inactive-ac-type 'nothing'   # solo su GNOME
```

Lo schermo può comunque spegnersi.

## 6. Preparare il nodo

```bash
cd ~/llm-cluster
./scripts/node.sh llm-1
```

Lo script legge da solo l'IP Tailscale e la versione di Kubernetes. Configura CRI-O, fa partire il kubelet solo quando Tailscale ha l'IP e scrive `/etc/kubernetes/llm-cluster.yaml`. Si può rilanciare; i file che sostituisce restano accanto con una `~` in fondo.

Il nome `llm-1` vale solo dentro Kubernetes: l'hostname del PC non cambia. Non sceglierne un altro, perché i manifest lo usano.

Se si ferma su `/etc/cni/net.d`, sono rimaste configurazioni di un vecchio cluster. Guardale, poi spostale:

```bash
sudo ls -l /etc/cni/net.d
sudo mv /etc/cni/net.d /etc/cni/net.d.vecchio
```

**Verifica:** l'ultima riga è `Pronto: llm-1, 100.x.y.z, Kubernetes v1.37.x`.

## 7. Creare il cluster

```bash
sudo kubeadm init --config /etc/kubernetes/llm-cluster.yaml
```

Dà accesso a `kubectl` per il tuo utente. Un eventuale file precedente viene conservato:

```bash
mkdir -p ~/.kube
[ ! -f ~/.kube/config ] || mv ~/.kube/config ~/.kube/config.vecchio
sudo install -m 600 -o "$USER" -g "$(id -gn)" /etc/kubernetes/admin.conf ~/.kube/config
kubectl get nodes
```

**Verifica:** `llm-1` compare come `NotReady`. È giusto: manca ancora la rete dei pod, che arriva al passo 8.

Questo file dà il controllo completo del cluster: non condividerlo.

## 8. Argo CD e tutto il resto

Argo CD legge questo repo con una chiave di sola lettura. Se `~/.ssh/argocd_llm` esiste già ed è registrata su GitHub, salta questo blocco:

```bash
ssh-keygen -t ed25519 -N '' -C argocd-llm -f ~/.ssh/argocd_llm
cat ~/.ssh/argocd_llm.pub
```

Aggiungila su GitHub in `llm-cluster` → **Settings** → **Deploy keys**, senza *Allow write access*. Poi:

```bash
./scripts/bootstrap.sh
kubectl -n argocd get applications -w
```

Lo script installa Flannel, crea i Secret con password casuali e avvia Argo CD, che installa il resto dal branch `main` su GitHub. In 3-5 minuti tutte le Application diventano `Synced` e `Healthy`, tranne `qwen4-engine`, che aspetta il passo 10.

**Verifica:**

```bash
kubectl get nodes                                                             # Ready
kubectl get node llm-1 -o jsonpath='{.status.allocatable.amd\.com/gpu}{"\n"}' # 2, oppure 1 senza iGPU
kubectl -n llm get gateway                                                    # PROGRAMMED True
```

## 9. Immagine del motore

```bash
./scripts/image.sh
```

Costruisce l'immagine da `~/qwen4-engine` e la pubblica nel registry del cluster, da cui la scarica ogni nodo. Si fa **una volta per versione, su un nodo solo**.

Il registry non è raggiungibile da Internet, dalla LAN o dagli altri dispositivi Tailscale: risponde solo ai nodi e ai pod. L'immagine non va pubblicata altrove, perché il progetto originale non ha una licenza che lo permetta.

Il tag è il commit del motore. Se lo script dice che il manifest è cambiato, salva e pubblica la modifica:

```bash
git commit -am "qwen4-engine: nuova immagine" && git push
```

## 10. Avviare il modello

La scheda contiene un solo modello. Se il motore gira già fuori dal cluster, fermalo prima, per esempio con `podman stop qwen4`.

L'avvio è manuale, così un push non riavvia mai il modello da solo. Premi **Sync** su `qwen4-engine` in [Argo CD](#uso-quotidiano), oppure:

```bash
kubectl -n argocd patch application qwen4-engine --type merge -p '{"operation":{"sync":{}}}'
kubectl -n llm get pods -w
```

Il primo avvio scarica i pesi e ne controlla l'impronta SHA-256. L'avanzamento si vede con `kubectl -n llm logs -f qwen4-engine-0 -c weights`.

**Se hai già i pesi** in `~/qwen4-engine/models`, copiali nel volume appena il pod è in `Init`:

```bash
D=$(kubectl get pv "$(kubectl -n llm get pvc models-qwen4-engine-0 -o jsonpath='{.spec.volumeName}')" -o jsonpath='{.spec.hostPath.path}')
sudo cp --reflink=auto ~/qwen4-engine/models/*.gguf "$D/"
kubectl -n llm delete pod qwen4-engine-0
```

I file copiati a mano non vengono ricontrollati. Su btrfs, nello stesso filesystem, la copia è immediata e non occupa altro spazio.

**Verifica:** il pod diventa `1/1 Running` in 5-15 secondi.

```bash
kubectl -n llm logs qwen4-engine-0 | tail -4
```

## 11. Prova finale

```bash
KEY=$(kubectl -n llm get secret qwen4-api-key -o jsonpath='{.data.api-key}' | base64 -d)
curl -s "http://$(tailscale ip -4):30080/v1/chat/completions" \
  -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' -H 'x-session-id: prova' \
  -d '{"messages":[{"role":"user","content":"Ciao, chi sei?"}],"max_tokens":300}' | jq '.choices[0].message.content, .timings.predicted_per_second'
./scripts/bench.sh
```

Riferimento, misurato con il motore nel container e 10,6 GiB di VRAM:

| Prova | Risultato |
|---|---|
| 1 chat | circa 220 token/s |
| 2 chat, totale | circa 325 token/s |
| 4 chat, totale | circa 410 token/s |
| Lettura di un prompt lungo | 4.000-4.500 token/s |

Il primo giro è più lento, circa 190 token/s: il motore impara quali parti del modello tenere in VRAM e lo ricorda ai riavvii.

---

## Uso quotidiano

**Collegare un'app** compatibile con OpenAI:

| Campo | Valore |
|---|---|
| Base URL | `http://<IP Tailscale>:30080/v1` |
| Chiave | `kubectl -n llm get secret qwen4-api-key -o jsonpath='{.data.api-key}' \| base64 -d` |
| Modello | `qwen4-35b-a3b` |
| Header facoltativo | `x-session-id`, uno per chat. Conta solo con due nodi |

Dal Gateway passano solo le rotte `/v1`. La porta risponde soltanto sull'IP Tailscale, non sulla rete di casa.

**Liberare la GPU**, per esempio per giocare. Le chat vengono salvate e il pod resta acceso:

```bash
./scripts/gpu.sh pausa
./scripts/gpu.sh riprendi
./scripts/gpu.sh stato
```

La pausa libera la VRAM. Per liberare anche la RAM: `kubectl -n llm scale sts/qwen4-engine --replicas=0`, e `--replicas=1` per riaccendere.

**Grafana**, dashboard *qwen4-engine*, su <http://localhost:3000> con utente `admin`:

```bash
kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo
kubectl -n monitoring port-forward svc/monitoring-grafana 3000:80
```

**Argo CD**, su <https://localhost:8080> con utente `admin`:

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
kubectl -n argocd port-forward svc/argocd-server 8080:443
```

## Aggiornare

**Configurazione:** cambia un file, commit e push. Argo CD applica tutto da solo, tranne `qwen4-engine`, che aspetta il Sync.

**Motore:** `git pull` in `~/qwen4-engine`, poi `./scripts/image.sh`, commit, push e Sync.

**Sistema:** aggiorna come al solito (`sudo pacman -Syu`, `sudo apt upgrade`, `sudo dnf upgrade`) e riavvia. Il cluster torna su da solo.

**Kubernetes:** una versione minore alla volta (1.37, poi 1.38), dopo aver controllato la [compatibilità di Envoy Gateway](https://gateway.envoyproxy.io/news/releases/matrix/). Prima kubeadm, poi il control plane, infine il kubelet:

```bash
# aggiorna il pacchetto kubeadm, vedi sotto
sudo kubeadm upgrade plan
sudo kubeadm upgrade apply v1.38.x      # la versione indicata da "plan"
# aggiorna i pacchetti cri-o, kubelet e kubectl
sudo systemctl daemon-reload && sudo systemctl restart crio kubelet
```

| Distribuzione | Prima | Pacchetti |
|---|---|---|
| Arch | – | `sudo pacman -S kubeadm`, poi `sudo pacman -S cri-o kubelet kubectl`. Conferma anche se sono in `IgnorePkg` |
| Debian, Ubuntu | metti `v1.38` in `kubernetes.list` e `cri-o.list`, dentro `/etc/apt/sources.list.d`, poi `sudo apt update` | `sudo apt install kubeadm`, poi `sudo apt install cri-o kubelet kubectl` |
| Fedora | metti `v1.38` in `/etc/yum.repos.d/kubernetes.repo` | `sudo dnf upgrade kubeadm`, poi `sudo dnf upgrade cri-o kubelet kubectl` |

Aggiorna anche `K8S` in `scripts/packages.sh`, che serve per i nodi nuovi.

**Certificati:** durano un anno e si rinnovano a ogni aggiornamento di Kubernetes. Se non aggiorni per molto tempo:

```bash
sudo kubeadm certs check-expiration
sudo kubeadm certs renew all && sudo reboot
```

Dopo il rinnovo ricopia `admin.conf` in `~/.kube/config`, come al passo 7.

## Spegnere e riaccendere il cluster

Dati, pesi e chat restano sul disco. Fermare solo i servizi lascerebbe accesi i container, quindi vanno chiusi prima:

```bash
sudo systemctl disable --now kubelet
sudo crictl stop --timeout 30 $(sudo crictl ps -q)
sudo crictl stopp $(sudo crictl pods -q --state ready)
sudo systemctl stop crio
```

Resta spento anche dopo un riavvio del PC. Per riaccenderlo:

```bash
sudo systemctl start crio
sudo systemctl enable --now kubelet
```

## Da containerd a CRI-O

Solo per un nodo creato prima di questo cambio. **Il cluster non va rifatto:** etcd, volumi, Secret e Argo CD restano dove sono. Cambia il programma che avvia i container, che riscarica le immagini.

1. Spegni il cluster come sopra, ma con `crictl -r unix:///run/containerd/containerd.sock` al posto di `crictl` e `containerd` al posto di `crio`.
2. Prepara il nodo:

   ```bash
   git pull
   ./scripts/node.sh llm-1
   ```

3. Riaccendi:

   ```bash
   sudo systemctl disable --now containerd
   sudo systemctl enable --now kubelet
   kubectl get nodes -o wide               # CONTAINER-RUNTIME cri-o://1.37.x
   ```

4. Quando il registry è attivo lancia `./scripts/image.sh`, poi fai il Sync di `qwen4-engine`.

**Per tornare indietro:** ferma kubelet e container, rimetti `unix:///run/containerd/containerd.sock` in `/var/lib/kubelet/config.yaml` e `/var/lib/kubelet/instance-config.yaml`, poi avvia containerd e kubelet. Le vecchie immagini sono ancora in `/var/lib/containerd`.

## Versione leggera per i test locali

Per provare il motore in Kubernetes su un solo PC, senza Argo CD, Gateway, Prometheus e Grafana. Usa la stessa preparazione del nodo e gli stessi manifest, ma li applica dalla cartella locale: **non servono commit, push o deploy key**.

> Questa variante non è stata provata su un cluster. Riusa pezzi già provati nella versione completa.

1. Segui i passi da 1 a 7. Tailscale serve anche qui: dà al nodo un IP che non cambia.
2. Al posto dei passi 8, 9 e 10:

   ```bash
   ./scripts/local.sh
   kubectl -n registry rollout status deploy/registry
   ./scripts/image.sh
   ./scripts/local.sh
   kubectl -n llm get pods -w
   ```

   Se hai già i pesi, copiali nel volume come al [passo 10](#10-avviare-il-modello).
3. Il motore risponde su questo PC finché il comando resta aperto:

   ```bash
   kubectl -n llm port-forward svc/qwen4-engine 9932
   ```

4. In un altro terminale:

   ```bash
   URL=http://127.0.0.1:9932 ./scripts/bench.sh
   ```

Dopo una modifica ai manifest rilancia `./scripts/local.sh`. Dopo una modifica al motore: commit in `~/qwen4-engine`, `./scripts/image.sh` e di nuovo `./scripts/local.sh`. Anche `./scripts/gpu.sh` funziona come sempre.

**Per passare alla versione completa** riparti dal passo 8: Argo CD prende in gestione quello che trova, con gli stessi volumi e la stessa chiave. Fai prima il push delle modifiche locali, perché Argo CD legge da GitHub.

## Aggiungere il secondo nodo

`llm-2` è un PC uguale, anche in un'altra casa. Ogni GPU ha il modello intero: tra le case viaggia solo testo. Preparalo quando è ancora vicino a te.

1. Su `llm-2` ripeti i passi 1-5, con `--hostname=llm-2` e **la stessa versione di Kubernetes**. Attiva anche l'accesso remoto con `sudo tailscale set --ssh`.
2. Su `llm-2`:

   ```bash
   cd ~/llm-cluster
   ./scripts/node.sh llm-2
   ```

3. Su `llm-1` crea il comando di ingresso, valido 24 ore:

   ```bash
   kubeadm token create --print-join-command
   ```

4. Su `llm-2` eseguilo con `sudo`, aggiungendo il nome:

   ```bash
   sudo kubeadm join ... --node-name llm-2
   ```

5. Nel repo metti `replicas: 2` in `platform/qwen4-engine/qwen4-engine.yaml`. Se vuoi alleggerire `llm-1`, sposta su `llm-2` i tre `nodeSelector` di `platform/monitoring/values.yaml`: il volume di Prometheus è legato al nodo, quindi va eliminato e la cronologia riparte da zero. Commit, push e Sync.
6. Se hai già i pesi, dopo il Sync puoi copiarli anche su `llm-2`, come al passo 10 ma con `models-qwen4-engine-1` e `qwen4-engine-1`. Altrimenti li scarica da solo.

**Verifica:**

```bash
kubectl get nodes -o wide               # due nodi Ready, INTERNAL-IP 100.x
kubectl -n llm get pods -o wide         # un pod per nodo
tailscale ping llm-2                    # deve finire con "via <IP>", non con "via DERP"
```

`via DERP` significa che il traffico passa da un server intermedio: funziona, ma è più lento. Per un collegamento diretto attiva UPnP su uno dei due router, oppure inoltra la porta UDP `41641` verso il nodo.

**Limiti da conoscere**

- Se `llm-1` è spento, `llm-2` dovrebbe continuare a rispondere, ma il cluster non è gestibile e i pod di `llm-2` non ripartono dopo un riavvio.
- Se un nodo cade, usa l'indirizzo dell'altro: non c'è un IP unico.
- Le sessioni vengono distribuite senza guardare il carico, quindi una GPU può essere piena e l'altra libera.

## Roam

[Pi Roam](https://github.com/earendil-works/pi/tree/main/apps/roam) è un'app web con agenti che scrivono codice ed eseguono comandi, usando il modello del cluster. Richiede il secondo nodo per le copie: in `platform/roam/backup.yaml` metti il suo nome in `kubernetes.io/hostname`.

```bash
./scripts/roam.sh prepara     # una volta, e a ogni nuova versione: crea le chiavi e pubblica l'immagine
./scripts/roam.sh apri        # stampa il link per entrare; lascia aperto il terminale
```

**Cosa possono fare gli agenti.** Lavorano solo nella home del pod: clona lì i repo, via HTTPS. Non vedono i file dei PC:

- le macchine SSH e Radius sono disattivate in `platform/roam/pi.json`, che dal pod non si può modificare;
- il pod esce solo verso Internet, il DNS e il Gateway del modello. PC, LAN, tailnet, registry e API di Kubernetes sono bloccati da `platform/roam/firewall.sh`.

Possono però leggere la API key del modello e tutto quello che metti nel pod, e inviarlo su Internet. Usa token Git con i permessi minimi.

**Copie.** Ogni 15 minuti il secondo nodo scarica i dati di Roam, compreso il codice non ancora inviato a Git ma senza `node_modules`, `.venv` e `.cache`. Tiene le ultime 48 copie, cioè circa 12 ore: per tenere il lavoro più a lungo usa Git. Se `llm-1` si spegne Roam si ferma, ma i dati sono al sicuro:

```bash
./scripts/roam.sh copie
./scripts/roam.sh ripristina copia-20261222T212354Z
```

Le copie contengono anche le chiavi salvate in Roam: chi amministra il secondo nodo può leggerle.

**Da Internet, con un tunnel Cloudflare.** Facoltativo. Serve un dominio gestito da Cloudflare; non si aprono porte sul router. Cloudflare gestisce HTTPS, quindi può vedere il traffico in chiaro. Nel pannello Zero Trust, in quest'ordine:

1. **Access → Applications**: un'applicazione *Self-hosted* per `roam.tuodominio.it`, con una regola *Allow* solo per le email ammesse. Senza, la pagina di Roam è aperta a tutta Internet.
2. **Networks → Tunnels**: un tunnel *Cloudflared*. Copia solo il token e salvalo con `./scripts/roam.sh tunnel`.
3. Nel tunnel, indirizzo pubblico `roam.tuodominio.it` verso `http://127.0.0.1:8799`. Attiva anche la verifica di Access nelle opzioni dell'indirizzo: così il tunnel rifiuta chi non è passato da lì.
4. In Roam, aperto con `roam.sh apri`: **Public address**, aggiungi `roam.tuodominio.it`, poi **Sign in another device** per entrare dal nuovo indirizzo.

`./scripts/roam.sh tunnel spegni` lo chiude.

**Nuova versione:** cambia il tag nelle due righe `image:` di `platform/roam/` (`versione-1`), lancia `./scripts/roam.sh prepara`, poi commit e push.

## Problemi comuni

| Sintomo | Causa probabile | Cosa fare |
|---|---|---|
| `node.sh` dice che Docker è attivo | Docker blocca il traffico inoltrato dei pod | `sudo systemctl disable --now docker docker.socket`. Podman non dà problemi |
| `node.sh` si ferma su firewall o SELinux | bloccano il traffico o i volumi dei pod | lo script scrive il comando da usare. Il firewall protegge anche il resto del PC: spegnilo solo dietro un router |
| Il nodo resta `NotReady` | Flannel non parte | `kubectl -n kube-flannel logs ds/kube-flannel-ds`. Di solito manca `tailscale0` |
| Il kubelet non parte | Tailscale non ha un IP | `systemctl status tailscale-ready`, poi `journalctl -u kubelet -e` |
| Il kubelet non parte dopo `pacman -Syu` | kubelet più nuovo del control plane | rivedi `IgnorePkg` al passo 3 e completa l'[aggiornamento](#aggiornare) |
| `kubectl` va in timeout, l'IP Tailscale è cambiato | i certificati contengono quello vecchio. Succede con un nuovo `tailscale login` | `./scripts/change-ip.sh` adatta il cluster. Se gestisci la tailnet puoi anche rimettere il vecchio IP: **Edit machine IPv4** nella console |
| Application `Unknown` | Argo CD non legge il repo | controlla la deploy key e rilancia `./scripts/bootstrap.sh` |
| Pod `ImagePullBackOff` su `qwen4-engine` | il registry è vuoto, spento, o non ha quel tag | `kubectl -n registry get pods`, poi `./scripts/image.sh` |
| Pod `Pending` | GPU non viste, oppure `amd.com/gpu` maggiore di quelle presenti | verifica del passo 8, poi `kubectl -n llm describe pod qwen4-engine-0` |
| Log con `no ROCm-capable device` | il pod vede una sola delle due GPU, o non ha il permesso di aprirle | con la iGPU attiva serve `amd.com/gpu: 2`. Per i permessi rilancia `./scripts/node.sh`, poi elimina il pod |
| Poco contesto o velocità bassa | altri programmi occupano la VRAM | `kubectl -n llm logs qwen4-engine-0 \| grep 'other programs'`, chiudili e fai `gpu.sh pausa` e `riprendi` |
| 401 | manca la chiave | aggiungi `Authorization: Bearer <chiave>` |
| Un nodo va a metà velocità, avviso `Qwen4AnticipazioneGuasta` in Prometheus | difetto ancora da capire, visto su un solo PC: il motore non anticipa più i token. Le risposte restano giuste | ricarica il modello: `./scripts/gpu.sh pausa qwen4-engine-1`, poi `riprendi` |
| Pod di `roam` in `ImagePullBackOff` o `CreateContainerConfigError` | manca l'immagine o il Secret | `./scripts/roam.sh prepara` |
| 503 dal Gateway | motore in pausa o in avvio | `./scripts/gpu.sh stato` |
| Gateway non `PROGRAMMED` con Envoy attivo | stato non ricalcolato | `kubectl -n envoy-gateway-system rollout restart deploy/envoy-gateway` |

**Usura dell'SSD:** il motore salva su disco le chat inattive, circa 92 MB ciascuna anche se brevi. Con un uso molto intenso conviene controllare *Total Bytes Written* con `smartctl`.

## Disinstallare

**Cancella tutto il cluster, compresi i pesi e le chat salvate.** Se vuoi tenere i pesi, copiali prima da `/var/lib/local-path`.

```bash
sudo kubeadm reset
sudo rm -rf /etc/cni/net.d/10-flannel.conflist /var/lib/local-path
sudo systemctl disable kubelet crio tailscale-ready
sudo rm -rf /etc/systemd/system/tailscale-ready.service /etc/systemd/system/kubelet.service.d/20-tailscale.conf /usr/local/sbin/tailscale-ready
sudo rm -f /etc/NetworkManager/conf.d/kubernetes.conf /etc/systemd/networkd.conf.d/llm-cluster.conf
sudo rm -f /etc/crio/crio.conf.d/90-llm-cluster.conf /etc/containers/registries.conf.d/llm-cluster.conf /etc/kubernetes/llm-cluster.yaml /etc/kubernetes/llm-kubelet.env /etc/modules-load.d/llm-cluster.conf /etc/sysctl.d/99-llm-cluster.conf
sudo systemctl unmask sleep.target suspend.target hibernate.target hybrid-sleep.target
sudo reboot
```

Il riavvio elimina le interfacce e le regole di rete rimaste. Tailscale resta attivo.
