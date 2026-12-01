#!/usr/bin/env bash
cd "$1" || exit 1
sed -i.b 's/pad(d.getMonth())/pad(d.getMonth() + 1)/' src/date.js && rm -f src/date.js.b
cat >> src/date.test.js <<'EOF'
import { formatDate } from "./date.js"
test("formatDate months start at 01", () => { assert.equal(formatDate(new Date(2026, 0, 5)), "2026-01-05") })
EOF
