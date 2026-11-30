#!/usr/bin/env bash
cd "$1" || exit 1
awk '/if \(action === "publish"\)/ { print "  if (action === \"delete\") return user.role === \"editor\" && post.authorId === user.id && post.status === \"draft\"" } { print }' \
  src/auth/can.js > src/auth/can.js.new && mv src/auth/can.js.new src/auth/can.js
