# Porta Roam su un indirizzo pubblico con un tunnel Cloudflare. Senza token aspetta, e Roam funziona lo stesso.
# Se il token cambia o viene cancellato il tunnel si chiude, entro un paio di minuti.
set -u
T=/run/secrets/cloudflared/token
[ -s $T ] || echo "tunnel spento: manca il token (./scripts/roam.sh tunnel)"
trap 'exit 0' TERM INT
until [ -s $T ]; do sleep 5 & wait $!; done
H=$(sha256sum < $T)
# su TCP (http2): la rete dei pod passa dentro Tailscale e i pacchetti UDP di QUIC non ci stanno
/cloudflared/usr/local/bin/cloudflared tunnel --no-autoupdate --protocol http2 --metrics 127.0.0.1:20241 run --token-file $T &
P=$!
trap 'kill $P; wait $P; exit 0' TERM INT
while kill -0 $P 2>/dev/null; do
  [ "$(sha256sum 2>/dev/null < $T)" = "$H" ] || { echo "token cambiato o cancellato: chiudo il tunnel"; kill $P; break; }
  sleep 10 & wait $!
done
wait $P
exit 1                                         # Kubernetes riavvia il container, che rilegge il token
