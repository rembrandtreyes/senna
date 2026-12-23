#!/usr/bin/env bash
# A team's own PRD, in its own format: its own numbering (UA-n), requirements outside the numbered
# list (the introduction and a table), a vague word, a suggested vendor, no non-goals and no
# metrics baseline. Runs only with --scaffold.
set -euo pipefail
mkdir -p docs/product src
cat > docs/product/usage-alerts.md <<'MD'
# Usage alerts

Author: Priya (Product) | Approved 2 Dec 2026 | Ticket: GROW-412

## Why
Customers find out they are over their plan's API quota when requests start failing. In November,
31 support tickets were about this. Admins must also be able to see current usage on the billing
page at any time.

## What we're building
| # | Requirement | Priority |
|---|---|---|
| UA-1 | Email the workspace admins when usage reaches 80% of the monthly quota | P0 |
| UA-2 | Email them again at 100% | P0 |
| UA-3 | Admins can change the 80% threshold per workspace | P1 |
| UA-4 | Alerts must go out fast | P0 |

An admin who gets the 80% email should not get it again in the same billing month.

## Notes
- Marcus suggested SendGrid for the emails.
- Slack notifications: phase 2, not now.
- Success = fewer quota tickets.
MD
cat > src/quota.js <<'JS'
// Monthly API quota per workspace. Requests over the quota are refused with 429.
const PLANS = { free: 10000, team: 250000 };
function overQuota(workspace) {
  return workspace.usedThisMonth >= PLANS[workspace.plan];
}
module.exports = { PLANS, overQuota };
JS
