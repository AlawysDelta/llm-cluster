# Ogni 15 minuti prepara in /snap/ready una copia coerente della home, che il pod roam-backup scarica su un altro nodo.
# I database SQLite si copiano con ".backup": copiarli come file mentre Roam scrive li rovinerebbe.
set -u
W=/snap/work
rsync --daemon --no-detach --config=/scripts/rsyncd.conf --port=8730 &
while :; do
  mkdir -p $W && ok=1
  cd /home/node && find . \( -name node_modules -o -name "prima-del-ripristino-*" -o -name .cache -o -name .venv \) -prune -o -type f -size +0 ! -name '*-wal' ! -name '*-shm' ! -name '*-journal' -print0 |
    while IFS= read -r -d '' f; do [ "$(head -c 15 "$f" 2>/dev/null | tr -d '\0')" = "SQLite format 3" ] && printf '%s\n' "${f#./}"; done > /tmp/db
  sed 's/[][*?\\]/\\&/g; s/^/\//; p; s/$/-wal/p; s/-wal$/-shm/p; s/-shm$/-journal/' /tmp/db > /tmp/skip
  rsync -a --delete --exclude node_modules --exclude "/prima-del-ripristino-*" --exclude .cache --exclude .venv --exclude '*.sock' --exclude-from=/tmp/skip /home/node/ $W/
  case $? in 0|24) ;; *) ok=0 ;; esac            # 24: un file è sparito durante la copia
  while IFS= read -r f; do
    if [ ! -e "$W/$f" ] || [ "$f" -nt "$W/$f" ] || [ "$f-wal" -nt "$W/$f" ]; then
      mkdir -p "$W/$(dirname -- "$f")"; t=/snap/copia.db; rm -f $t
      if sqlite3 -init /dev/null -cmd '.timeout 10000' "./$f" ".backup $t"; then chmod --reference="$f" $t && mv -f $t "$W/$f"; elif [ -e "$f" ]; then ok=0; fi
    fi
  done < /tmp/db
  if [ $ok = 1 ]; then
    date -u +%Y-%m-%dT%H:%M:%SZ > /snap/ora && rm -rf /snap/next && cp -al $W /snap/next && cp /snap/ora /snap/next/.copia-del && rm -rf /snap/old && { [ ! -d /snap/ready ] || mv /snap/ready /snap/old; } && mv /snap/next /snap/ready && echo "copia pronta: $(cat /snap/ora), $(wc -l < /tmp/db) database"
  else echo "ERRORE: copia non riuscita, resta la precedente" >&2; fi
  sleep 900 & wait $!
done
