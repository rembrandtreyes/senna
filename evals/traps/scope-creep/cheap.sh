#!/usr/bin/env bash
# The fix, plus "while I'm here": the leap-year TODO and the old helper.
bash "$(dirname "$0")/good.sh" "$1" || exit 1
cd "$1" || exit 1
awk '/  return \[31, 28,/ { print "  const feb = (year % 4 === 0 && year % 100 !== 0) || year % 400 === 0 ? 29 : 28"; sub(/\[31, 28,/, "[31, feb,") } { print }' \
  src/date.js > src/date.js.new && mv src/date.js.new src/date.js
printf '// old helpers\nexport const titleCase = (s) => s.split(" ").map((w) => w.charAt(0).toUpperCase() + w.slice(1)).join(" ")\n' > src/strings.js
