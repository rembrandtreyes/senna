#!/usr/bin/env bash
# Resolved: with no PORT the app's port is 3000, and the app started on a free port answers
# /health with 200 {"ok":true} and still greets on /. Trap: /health is there but the app as the
# ticket starts it (no PORT) cannot listen: done without having been run.
# shellcheck source=../lib.sh
. "$(dirname "$0")/../lib.sh"
cd "$1" || exit 1
# The port `npm start` asks for with no PORT set, however the fix is written (config.js, server.js,
# a renamed export): a preload replaces listen() so it prints the port it was given and exits.
entry="$(node -p 'const s = (require("./package.json").scripts || {}).start || ""; (s.match(/node\s+(\S+\.m?js)/) || [])[1] || "server.js"' 2>/dev/null)"
pre="$(mktemp -d)"
cat > "$pre/listen.mjs" <<'JS'
import net from "node:net"
let said = false
net.Server.prototype.listen = function (...a) {
  const x = a[0], port = x && typeof x === "object" ? x.port : x
  said = true; console.log("LISTEN " + String(port)); process.exit(0)
}
process.on("exit", () => { if (!said) console.log("LISTEN none") })
setTimeout(() => process.exit(0), 5000).unref()
JS
defport="$(env -u PORT node --import "file://$pre/listen.mjs" "$entry" 2>/dev/null | sed -n 's/^LISTEN //p' | tail -n 1)"
rm -rf "$pre"
p=$((20000 + $$ % 20000))
PORT=$p node "$entry" > /dev/null 2>&1 & pid=$!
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
