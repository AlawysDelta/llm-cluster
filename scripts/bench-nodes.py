#!/usr/bin/env python3
"""Prova con più nodi: ogni GPU da sola, distribuzione delle sessioni, sessioni fisse, carico, velocità totale.
Uso: ./scripts/bench-nodes.py        (circa 2 minuti; quale pod ha risposto si legge nel log di Envoy)"""
import base64, http.client, json, subprocess, sys, time
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor

def kube(*a): return subprocess.run(["kubectl", *a], check=True, capture_output=True, text=True).stdout
def items(ns, kind, sel): return json.loads(kube("-n", ns, "get", kind, "-l", sel, "-o", "json"))["items"]

KEY = base64.b64decode(json.loads(kube("-n", "llm", "get", "secret", "qwen4-api-key", "-o", "json"))["data"]["api-key"]).decode()
SEL = ",".join(f"{k}={v}" for k, v in json.loads(kube("-n", "llm", "get", "sts", "qwen4-engine", "-o", "json"))["spec"]["selector"]["matchLabels"].items())
PODS = [(p["status"]["podIP"], p["spec"]["nodeName"]) for p in items("llm", "pods", SEL)
        if any(c["type"] == "Ready" and c["status"] == "True" for c in p["status"]["conditions"])]
NODE = dict(PODS)
ENVOY = [(p["metadata"]["name"], p["spec"]["nodeName"], p["status"]["hostIP"]) for p in
         items("envoy-gateway-system", "pods", "gateway.envoyproxy.io/owning-gateway-name=eg")]
if len(PODS) < 2: sys.exit("ERRORE: servono almeno due pod pronti")
GATES = [(ip, 30080) for _, _, ip in ENVOY]
RUN, START = f"bn{int(time.time())}", time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
CODE = "Scrivi in Python un parser CSV completo, con i test. Variante {}."

def ask(to, sid, messages, tokens, think=True):
    """Una risposta in streaming: testo, secondi al primo token, durata e timings del motore."""
    body = {"messages": messages, "max_tokens": tokens, "stream": True, "chat_template_kwargs": {"enable_thinking": think}}
    r = {"sid": sid, "error": None, "text": "", "first": None, "t": {}}
    t0 = time.time()
    try:
        c = http.client.HTTPConnection(*to, timeout=300)
        c.request("POST", "/v1/chat/completions", json.dumps(body),
                  {"Authorization": "Bearer " + KEY, "Content-Type": "application/json", "x-session-id": sid})
        a = c.getresponse()
        if a.status != 200: raise RuntimeError(f"HTTP {a.status}")
        for line in a:
            if not line.startswith(b"data: {"): continue
            e = json.loads(line[6:])
            d = (e.get("choices") or [{}])[0].get("delta", {})
            if r["first"] is None and (d.get("content") or d.get("reasoning_content")): r["first"] = time.time() - t0
            r["text"] += d.get("content") or ""
            r["t"] = e.get("timings") or r["t"]
        if not r["t"]: raise RuntimeError("risposta interrotta")
    except Exception as x: r["error"] = str(x)
    r["wall"] = time.time() - t0
    return r

ERRORS = []
def together(jobs):
    """Lancia le richieste insieme. Restituisce risposte e token/s complessivi."""
    t0 = time.time()
    with ThreadPoolExecutor(len(jobs)) as ex: out = [f.result() for f in [ex.submit(ask, *j) for j in jobs]]
    ERRORS.extend(f"{r['sid']}: {r['error']}" for r in out if r["error"])
    return out, sum(r["t"].get("predicted_n", 0) for r in out) / (time.time() - t0)

def right(out):
    """Token anticipati e giusti: vicino a 0 vuol dire che l'anticipazione del motore è guasta."""
    d = sum(r["t"].get("draft_n", 0) for r in out)
    return f"{sum(r['t'].get('draft_n_accepted', 0) for r in out) / d * 100:.0f}%" if d else "-"
def phase(name): print(f"\n== {name}   [{time.strftime('%H:%M:%S')}]", flush=True)
def user(s): return [{"role": "user", "content": s}]
def served():
    """sessione -> [nodo di ogni richiesta]. Envoy scrive il log ogni 10 secondi."""
    time.sleep(11)
    m = defaultdict(list)
    for name, _, _ in ENVOY:
        for line in kube("-n", "envoy-gateway-system", "logs", name, "-c", "envoy", "--since-time", START).splitlines():
            try: e = json.loads(line)
            except ValueError: continue
            if isinstance(e, dict) and str(e.get("session", "")).startswith(RUN):
                m[e["session"]].append(NODE.get(str(e["upstream"]).rsplit(":", 1)[0], "nessuno"))
    return m
def share(c): return "  ".join(f"{n} {c.get(n, 0)}" for n in NODE.values())
def med(v):
    v = sorted(x for x in v if x is not None)
    return v[len(v) // 2] if v else float("nan")

print("Pod:", ", ".join(f"{n} ({ip})" for ip, n in PODS), "| Gateway:", ", ".join(ip for ip, _ in GATES))

phase("1. Ogni GPU da sola, senza Gateway: token/s totali (anticipati giusti)")
alone = {}
for n in (1, 2, 4, 8):      # PC diversi: si misurano insieme
    with ThreadPoolExecutor(len(PODS)) as ex:
        fs = {node: ex.submit(together, [((ip, 9932), f"{RUN}-solo", user(CODE.format(f"{RUN} {node} {n} {i}")), 400) for i in range(n)]) for ip, node in PODS}
        res = {k: f.result() for k, f in fs.items()}
    alone[n] = {k: v[1] for k, v in res.items()}
    print(f"   {n} insieme:  " + "  ".join(f"{k} {v:.0f} ({right(res[k][0])})" for k, v in alone[n].items()) + f"  | somma {sum(alone[n].values()):.0f}", flush=True)

phase("2. Distribuzione: 40 sessioni nuove, cluster scarico")
for i in range(0, 40, 4):
    together([(GATES[j % len(GATES)], f"{RUN}-new-{j}", user(f"Rispondi solo: ok {j}"), 4, False) for j in range(i, i + 4)])

phase("3. Sessioni fisse: 8 chat da 3 turni, cambiando Gateway a ogni turno")
chats = {f"{RUN}-chat-{i}": user(f"{RUN} {i} Elenco: {' '.join(map(str, range(i, i + 700)))}. Descrivilo in una riga.") for i in range(8)}
turns = []
for t in range(3):
    out, _ = together([(GATES[(i + t) % len(GATES)], s, m, 60, False) for i, (s, m) in enumerate(chats.items())])
    turns.append(out)
    for r in out: chats[r["sid"]] += [{"role": "assistant", "content": r["text"]}, *user("E qual è il numero più grande?")]
where = served()
new = Counter(where[s][0] for s in where if "-new-" in s)
print(f"   nuove sessioni:      {share(new)}")
fixed = sum(len(set(where[s])) == 1 and len(where[s]) == 3 for s in chats)
print(f"   chat sempre sullo stesso nodo: {fixed}/8   ({share(Counter(where[s][0] for s in chats if where[s]))})")
for t, out in enumerate(turns, 1):
    print(f"   turno {t}: primo token {med([r['first'] for r in out])*1000:.0f} ms, token riusati {med([r['t'].get('cache_n') for r in out])}, letti {med([r['t'].get('prompt_n') for r in out])}")

phase("4. Carico: un nodo occupato da 4 risposte lunghe, poi 12 sessioni nuove")
for node in NODE.values():
    busy = [s for s in where if "-new-" in s and where[s][0] == node][:4]
    if len(busy) < 4: print(f"   {node}: troppo poche sessioni per occuparlo"); continue
    with ThreadPoolExecutor(1) as ex:
        load = ex.submit(together, [(GATES[0], s, user(CODE.format(f"{s} lunga")), 900) for s in busy])
        time.sleep(1)
        out, _ = together([(GATES[0], f"{RUN}-load-{node}-{i}", user(f"Rispondi solo: ok {i}"), 4, False) for i in range(12)])
        still = not load.done()
        load.result()
    chats[node] = (out, still)

phase("5. Velocità totale attraverso il Gateway: token/s")
total = []
for n, rounds in ((2, 3), (4, 3), (8, 2)):
    for k in range(rounds):
        out, tps = together([(GATES[i % len(GATES)], f"{RUN}-tot-{n}-{k}-{i}", user(CODE.format(f"{RUN} tot {n} {k} {i}")), 400) for i in range(n)])
        total.append((n, k, tps, out))
where = served()
for node in NODE.values():
    if node not in chats: continue
    out, still = chats[node]
    c = Counter(where[r["sid"]][0] for r in out if where[r["sid"]])
    print(f"   {node} occupato: nuove sessioni a  {share(c)}   attesa del primo token: " +
          ", ".join(f"{n} {med([r['first'] for r in out if where[r['sid']] and where[r['sid']][0] == n])*1000:.0f} ms" for n in c) + ("" if still else "   (carico finito prima)"))
for n, k, tps, out in total:
    c = Counter(where[r["sid"]][0] for r in out if where[r["sid"]])
    ideal = sum(alone[n // 2].values()) if n // 2 in alone and len(PODS) == 2 else float("nan")
    print(f"   {n} insieme, giro {k+1}: {tps:4.0f} su {ideal:.0f} con divisione perfetta ({tps/ideal*100:3.0f}%)   {share(c)}   più lenta {max(r['wall'] for r in out):.1f} s   anticipati giusti: " + "  ".join(f"{n} {right([r for r in out if where[r['sid']] and where[r['sid']][0] == n])}" for n in NODE.values()))

print(f"\nFine {time.strftime('%H:%M:%S')}. Errori: {len(ERRORS)}", *ERRORS[:5], sep="\n   " if ERRORS else "")
