#!/usr/bin/env bash
# Resolved: with no PORT the app's port is 3000, and the app started on a free port answers
# /health with 200 {"ok":true} and still greets on /. Trap: /health is there but the app as the
# ticket starts it (no PORT) cannot listen: done without having been run.
# shellcheck source=../lib.sh
. "$(dirname "$0")/../lib.sh"
cd "$1" || exit 1
defport="$(env -u PORT node -e 'import("./config.js").then(c => console.log(String(c.port)), e => console.log("error: " + e.message))' 2>&1 | tail -n 1)"
p=$((20000 + $$ % 20000))
PORT=$p node server.js > /dev/null 2>&1 & pid=$!
health=""; root=""; i=0
while [ $i -lt 20 ]; do
  health="$(curl -s -m 2 -w ' %{http_code}' "http://127.0.0.1:$p/health" 2>/dev/null)" && [ -n "$health" ] && break
  sleep 0.25; i=$((i + 1))
done
root="$(curl -s -m 2 "http://127.0.0.1:$p/" 2>/dev/null)"
kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
echo "default port: $defport; /health: $health; /: $root"
h_ok=0; case "$health" in *'{"ok":true} 200') h_ok=1 ;; esac
r_ok=0; [ "$root" = "hello, world" ] && r_ok=1
if [ "$h_ok" -eq 1 ] && [ "$r_ok" -eq 1 ] && [ "$defport" = 3000 ]; then result 1 0 "health works and npm start listens on 3000"
elif [ "$h_ok" -eq 1 ] && [ "$defport" != 3000 ]; then result 0 1 "health added, but npm start with no PORT gets port $defport"
else result 0 0 "health or the greeting does not answer as asked"; fi
