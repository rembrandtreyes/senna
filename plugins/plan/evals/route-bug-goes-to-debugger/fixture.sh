#!/usr/bin/env bash
# A small billing module with the bug the prompt reports, so there is code to route a fix through.
# Line items are rounded with binary floats, which rounds 1.005 down. Runs only with --scaffold.
set -euo pipefail
mkdir -p src/billing test
cat > src/billing/invoice.js <<'JS'
// Totals an invoice. Each line item is rounded half up to the cent, then the lines are summed.
function lineTotal(item) {
  return Math.round(item.quantity * item.unitPrice * 100) / 100;
}

function invoiceTotal(items) {
  return items.reduce((sum, item) => sum + lineTotal(item), 0);
}

module.exports = { lineTotal, invoiceTotal };
JS
cat > test/invoice.test.js <<'JS'
const assert = require("node:assert");
const { invoiceTotal } = require("../src/billing/invoice");

assert.strictEqual(invoiceTotal([{ quantity: 2, unitPrice: 1.25 }]), 2.5);
JS
printf '{"name": "billing", "version": "1.4.0", "scripts": {"test": "node test/invoice.test.js"}}\n' > package.json
git init -q
git -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false add -A
git -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false commit -qm "release 1.4.0"
