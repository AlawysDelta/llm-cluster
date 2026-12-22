# llm-cluster

llama.cpp con Qwen4 su due nodi k3s in due case, gestito da Argo CD. La preparazione dei nodi e l'uso
sono in [docs/guida.md](docs/guida.md).

| Wave | Application | Cosa installa |
|---|---|---|
| 0 | `argocd` | Argo CD, che gestisce anche sé stesso |
| 1 | `amd-device-plugin`, `envoy-gateway` | GPU come risorsa, controller del Gateway |
| 2 | `gateway` | Envoy su ogni nodo, porta 30080 |
| 3 | `monitoring` | Prometheus, Grafana, node-exporter |
| 4 | `metrics` | raccolta da llama.cpp, qwen4-engine ed Envoy, dashboard |
| 5 | `llama` | il modello: **Sync manuale** |

Struttura e manifest derivano da `AlawysDelta/lab`.
