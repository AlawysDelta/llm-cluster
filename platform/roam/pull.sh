# Scarica la copia da Roam ogni 15 minuti e tiene le ultime 48. I file uguali tra una copia e l'altra occupano spazio una volta sola.
set -u
export RSYNC_PASSWORD="$(cut -d: -f2 /run/secrets/backup/rsyncd.secrets)"
cd /backup
while :; do
  rm -rf nuova; mkdir nuova
  if rsync -a --timeout=120 --link-dest=/backup/ultima/ rsync://roam@roam-backup-source:8730/home/ nuova/ && [ -s nuova/.copia-del ]; then
    N=$(tr -d ':-' < nuova/.copia-del); [[ "$N" =~ ^[0-9]{8}T[0-9]{6}Z$ ]] || { echo "ERRORE: data della copia non valida" >&2; sleep 60; continue; }
    rm -rf "copia-$N"; mv nuova "copia-$N"; ln -sfn "copia-$N" ultima; echo "salvata copia-$N"
    ls -d copia-* | sort | head -n -48 | xargs -r rm -rf
    sleep 900
  else echo "ERRORE: Roam non risponde, riprovo tra un minuto" >&2; sleep 60; fi
done
