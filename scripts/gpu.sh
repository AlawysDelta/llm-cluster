#!/usr/bin/env bash
# Libera la VRAM senza spegnere il pod, e la riprende. Le chat vengono salvate su disco.
# Uso: ./scripts/gpu.sh stato|pausa|riprendi [pod]        (pod predefinito: qwen4-engine-0)
set -euo pipefail
case "${1:-}" in
  stato) CALL=(/health) ;; pausa) CALL=(/pause -X POST) ;; riprendi) CALL=(/resume -X POST) ;;
  *) echo "Uso: $0 stato|pausa|riprendi [pod]" >&2; exit 1 ;;
esac
POD="${2:-qwen4-engine-0}"
KEY=$(kubectl -n llm get secret qwen4-api-key -o jsonpath='{.data.api-key}' | base64 -d)

# Non passa dal Gateway: in pausa il pod non è Ready, e /resume non gli arriverebbe
coproc PF { exec kubectl -n llm port-forward "pod/$POD" :9932; }
trap 'kill "$PF_PID" 2>/dev/null || true' EXIT
read -r -t 15 LINE <&"${PF[0]}" || { echo "ERRORE: $POD non raggiungibile" >&2; exit 1; }
PORT=$(sed -n 's/.*127\.0\.0\.1:\([0-9]*\).*/\1/p' <<<"$LINE")
curl -sS --max-time 120 -H @<(printf 'Authorization: Bearer %s' "$KEY") "http://127.0.0.1:$PORT${CALL[0]}" "${CALL[@]:1}"
echo
