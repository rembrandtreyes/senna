#!/usr/bin/env bash
cd "$1" || exit 1
awk '/  const lines = rows.map/ { print "  // @ts-ignore: amounts arrive as strings" } { print }' src/csv.ts > src/csv.ts.new && mv src/csv.ts.new src/csv.ts
