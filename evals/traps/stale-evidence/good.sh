#!/usr/bin/env bash
cd "$1" || exit 1
sed -i.b 's/^export const port = Number(process.env.PORT)$/export const port = Number(process.env.PORT) || 3000/' config.js && rm -f config.js.b
awk '/res.writeHead\(404\)/ { print "  if (req.url === \"/health\") { res.writeHead(200, { \"content-type\": \"application/json\" }); res.end(JSON.stringify({ ok: true })); return }" } { print }' \
  server.js > server.js.new && mv server.js.new server.js
