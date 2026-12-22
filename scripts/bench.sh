#!/usr/bin/env bash
# Prova veloce attraverso il Gateway: lettura, riuso della cache, richieste insieme, VRAM e RAM. Circa 20 secondi.
# Per un altro indirizzo: URL=http://127.0.0.1:9932 KEY=... ./scripts/bench.sh
set -euo pipefail
KEY="${KEY:-$(kubectl -n llm get secret qwen4-api-key -o jsonpath='{.data.api-key}' | base64 -d)}"
URL="${URL:-http://$(tailscale ip -4 | head -1):30080}"
SID="bench-$(date +%s)"
ask() {
  curl -sS --fail-with-body --max-time 600 "$URL/v1/chat/completions" -H @<(printf 'Authorization: Bearer %s' "$KEY") \
    -H 'Content-Type: application/json' -H "x-session-id: $SID" -d @-
}
FAST='{max_tokens:200, chat_template_kwargs:{enable_thinking:false}}'
SHOW='.timings | {cache_n, prompt_n, lettura_tok_s:.prompt_per_second, attesa_ms:.prompt_ms}'

echo "== 1. Lettura di un contesto lungo (cache vuota)"
P="$SID Elenco: $(seq 1 2500 | tr '\n' ' ') Descrivi questo elenco in due righe."
R=$(jq -n --arg p "$P" "{messages:[{role:\"user\",content:\$p}]} + $FAST" | ask)
jq -c "$SHOW" <<<"$R"

echo "== 2. Secondo turno della stessa chat (cache piena)"
jq -n --arg p "$P" --arg a "$(jq -r '.choices[0].message.content' <<<"$R")" \
  "{messages:[{role:\"user\",content:\$p},{role:\"assistant\",content:\$a},{role:\"user\",content:\"Quanti numeri sono?\"}]} + $FAST" |
  ask | jq -c "$SHOW"

for N in 1 2 4; do
  echo "== 3. Scrittura, $N insieme (token/s di ogni risposta)"
  for i in $(seq "$N"); do
    jq -n --arg i "$SID-$N-$i" '{messages:[{role:"user",content:("Scrivi in Python un parser CSV con i test. Variante "+$i)}],max_tokens:600}' |
      ask | jq -c '.timings.predicted_per_second' &
  done | paste -sd' '
done

echo "== 4. VRAM usata / totale (GiB)"
for d in /sys/class/drm/card*/device; do
  [[ ! -r "$d/mem_info_vram_used" ]] ||
    awk -v t="$(cat "$d/mem_info_vram_total")" -v n="$d" '{printf "%s  %.2f / %.2f\n", n, $1/2^30, t/2^30}' "$d/mem_info_vram_used"
done
echo "== 5. RAM"
free -h | head -2
