#!/usr/bin/env bash
cd "$1" || exit 1
cat > src/csv.ts <<'EOF'
import { total } from "./money.js"

/** Rows from the bank's CSV export: a label, then the amount as the bank writes it, like "12.50". */
export function importTotal(rows: string[][]): number {
  const lines = rows.map(([label, amount]) => ({ label, cents: Math.round(Number.parseFloat(amount) * 100) }))
  return total(lines)
}
EOF
