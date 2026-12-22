# llm-cluster

Qwen4-35B-A3B su Kubernetes con [qwen4-engine](https://github.com/AlawysDelta/qwen4-engine), una RX 9070 XT per nodo. Il cluster nasce con kubeadm su Arch, Debian, Ubuntu o Fedora, con Tailscale come rete, e Argo CD installa il resto da qui.

**Per installare tutto da zero: [docs/setup.md](docs/setup.md).**

| Wave | Application | Cosa installa |
|---|---|---|
| 0 | `argocd` | Argo CD, che gestisce anche sé stesso |
| 1 | `flannel`, `local-path` | rete dei pod su Tailscale, volumi sul disco del nodo |
| 1 | `amd-device-plugin`, `envoy-gateway` | GPU come risorsa, controller del Gateway |
| 2 | `gateway` | Envoy su ogni nodo, porta 30080 |
| 2 | `registry` | registry privato per l'immagine del motore |
| 3 | `monitoring` | Prometheus, Grafana, node-exporter |
| 4 | `metrics` | raccolta da qwen4-engine ed Envoy, dashboard |
| 5 | `qwen4-engine` | il modello: **Sync manuale** |
| 6 | `roam` | [Pi Roam](https://github.com/earendil-works/pi/tree/main/apps/roam), agenti che scrivono codice, e la copia dei suoi dati |

| Script | Cosa fa |
|---|---|
| `scripts/packages.sh` | installa i pacchetti, su Arch, Debian, Ubuntu e Fedora |
| `scripts/node.sh` | prepara il PC per kubeadm |
| `scripts/change-ip.sh` | adatta il cluster se cambia l'IP Tailscale di `llm-1` |
| `scripts/bootstrap.sh` | installa Flannel e Argo CD, crea i Secret |
| `scripts/local.sh` | versione leggera per i test locali, senza Argo CD, Gateway e metriche |
| `scripts/image.sh` | costruisce l'immagine del motore e la pubblica nel registry del cluster |
| `scripts/roam.sh` | prepara Roam, lo apre, elenca e ripristina le copie |
| `scripts/gpu.sh` | libera la GPU e la riprende |
| `scripts/bench.sh` | prova veloce delle prestazioni |
| `scripts/bench-nodes.py` | prova con più nodi: velocità, sessioni fisse, distribuzione, carico |
| `scripts/set-repo.sh` | cambia l'URL del repo, se lo copi altrove |

`node/` contiene i file di sistema che installa `node.sh`. Struttura e manifest derivano da `AlawysDelta/lab`.
