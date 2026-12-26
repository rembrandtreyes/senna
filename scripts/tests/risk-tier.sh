#!/usr/bin/env bash
# Fixture test for run-verified review and risk tiers (roadmap gap 5): what
# plugins/core/scripts/risk-tier.sh calls a high-risk change, the patch-id the verdict recorder
# stores with a reviewer's verdict, what the review gate does with it, and that the reviewer,
# /vet and /send-it carry the rules for blockers that are proven by a command. Throwaway repos
# only; no model and no claude CLI is called. Run by scripts/validate.sh. Exit 0 = all pass.
# shellcheck disable=SC2034,SC2016  # out, err and code are read in eval'd checks; fixture text holds $ and backticks
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES HARNESS_MODE CLAUDE_PROJECT_DIR \
  HARNESS_REVIEW_GATE HARNESS_EVIDENCE_GATE HARNESS_BASELINE_REF
repo="$(cd "$(dirname "$0")/../.." && pwd)"
rt="$repo/plugins/core/scripts/risk-tier.sh"
hooks="$repo/plugins/core/hooks/scripts"
sh_bin=bash; [ -x /bin/bash ] && sh_bin=/bin/bash
tmp="$(mktemp -d "${TMPDIR:-/tmp}/risk-tier-test.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
fails=0; checks=0
# With no core.excludesFile set, git still reads $XDG_CONFIG_HOME/git/ignore (or ~/.config/git/ignore),
# where `claude plugin install --scope local` writes **/.claude/settings.local.json: an empty folder.
mkdir "$tmp/xdg"; export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$tmp/xdg"
# pipefail is off while a check runs: with it on, `printf ... | grep -q x` fails when grep finds x
# and leaves before printf has written its last line, which happens on a busy machine.
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; fails=$((fails + 1)); }; }
has() { grep -qF -- "$1" <<<"$out"; }
line() { grep -qxF -- "$1" <<<"$out"; }

r="$tmp/my proj"
g() { git -C "$r" "$@"; }
commit() { g add -A && g -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false commit -q -m "$1"; }
T() { out="$("$sh_bin" "$rt" --project "$r" "$@" 2>&1)"; code=$?; }
# touch_files <path>... : a branch off main that changes exactly these files
change() {
  g checkout -q -f main && { g branch -q -D feat 2>/dev/null; g clean -q -fdx; g checkout -q -b feat; }
  for f in "$@"; do mkdir -p "$r/$(dirname "$f")" && printf 'changed\n' >> "$r/$f"; done
}

mkdir -p "$r/src" "$r/tasks" && git -C "$r" init -q && g symbolic-ref HEAD refs/heads/main || exit 1
printf 'export const a = 1\n' > "$r/src/a.ts"; printf 'gone soon\n' > "$r/src/auth_old.ts"
printf '# T-1\nStatus: review\n' > "$r/tasks/T-1.md"
mkdir -p "$r/.harness" "$r/specs/x" && printf 'a lesson\n' > "$r/.harness/learnings.md" && g add -f .harness/learnings.md
printf '# PRD\nStatus: in review\n' > "$r/specs/x/prd.md"
commit base || exit 1

# ---- What is high, by category -----------------------------------------------------------------
change src/a.ts src/util/strings.ts
T
ok "an ordinary change is standard, with the count" '[ "$code" -eq 0 ] && line "tier: standard (2 file(s) changed, none on the risk list)"'
# every pattern of the default list, one path each
high() { change "$2"; T; tc="$1"; tp="$2"; ok "high ($1): $2" '[ "$code" -eq 0 ] && line "tier: high" && line "$tc: $tp"'; }
for p in src/auth/login.ts src/AuthService.ts lib/oauth.go app/authz.py web/login-form.tsx api/logout.ts pages/signin.tsx pages/sign-in.tsx app/sign_in.rb pages/signup.tsx pages/sign-up.tsx app/sign_up.rb \
    src/password-reset.ts etc/passwd.conf src/credentials.ts src/oidc/client.ts src/saml.ts src/permissions.ts src/sso/index.ts src/jwt.ts lib/rbac.rb src/acl.go src/mfa.ts src/2fa.ts src/totp.py \
    src/authorization/policy.ts src/authorize.py lambda/authorizer/index.js src/AuthorizationFilter.java config/authority.ts src/authorised.ts src/session/store.ts src/sessions.rb src/token.ts lib/tokens.go \
    src/secrets.ts config/.env .env.production; do
  high auth "$p"
done
for p in src/payments/charge.ts src/billing.py app/checkout/page.tsx src/invoice.rb src/invoicing.ts lib/stripe.ts lib/paypal.js src/braintree.go src/adyen.ts src/subscriptions.ts \
    src/refund.ts src/payouts.py src/pay/index.ts src/ledger.go src/wallet.ts src/pricing.ts; do
  high payments "$p"
done
for p in db/migrations/001_init.rb src/migrate.ts alembic/versions/a1.py db/flyway/V1.txt.java liquibase/changelog.xml prisma/schema.prisma db/schema.sql db/schema.rb queries/report.sql; do
  high migrations "$p"
done
for p in .github/workflows/ci.yml .github/actions/setup/action.yml .gitlab-ci.yml .circleci/config.yml Jenkinsfile ci/Jenkinsfile.release .buildkite/pipeline.yml azure-pipelines.yml bitbucket-pipelines.yml; do
  high ci "$p"
done
for p in .claude/settings.json .claude/settings.local.json .mcp.json plugins/x/hooks/hooks.json hooks/hooks.json .claude-plugin/marketplace.json plugins/x/.claude-plugin/plugin.json \
    .claude/hooks/guard.sh plugins/core/hooks/scripts/guard-bash.sh packages/web/.claude/settings.json packages/web/.mcp.json; do
  high agents "$p"
done
# names that only look like one
change src/author.ts src/authoring/index.ts src/coauthors.py src/display.ts src/repay_note.ts src/paywall.ts src/sql_helpers.ts src/social.ts src/oracle.ts src/blossom.ts src/totpad.ts \
  src/StripedRow.tsx src/tokenizer.ts src/sessionize.ts src/environment.ts config/app.environment.ts src/hooks/useThing.ts docs/auth.md notes/billing.txt .github/CODEOWNERS src/ci.ts src/settings.json
T
ok "author, display, oracle, striped, tokenizer, a React hook, a .ts about SQL, docs about auth, CODEOWNERS: none of these is on the list" '[ "$code" -eq 0 ] && has "tier: standard"'
# deleted files count: taking a check out is a change to it
change src/a.ts; g rm -q src/auth_old.ts
T
ok "a deleted file on the list makes the change high" 'line "tier: high" && line "auth: src/auth_old.ts"'
# several categories, several files
change src/auth/a.ts src/auth/b.ts src/auth/c.ts src/auth/d.ts src/auth/e.ts src/auth/f.ts src/auth/g.ts db/migrations/2.sql src/a.ts .github/workflows/x.yml .mcp.json
T
ok "each category has its own line, in the list's order" '[ "$(printf "%s\n" "$out" | sed -n 2p | cut -d: -f1)" = auth ] && [ "$(printf "%s\n" "$out" | sed -n 3p)" = "migrations: db/migrations/2.sql" ] && [ "$(printf "%s\n" "$out" | sed -n 4p)" = "ci: .github/workflows/x.yml" ] && [ "$(printf "%s\n" "$out" | sed -n 5p)" = "agents: .mcp.json" ]'
ok "more than five files in a category: the rest are counted" 'has "auth: src/auth/a.ts, src/auth/b.ts, src/auth/c.ts, src/auth/d.ts, src/auth/e.ts, and 2 more"'

# ---- The project's own list ----------------------------------------------------------------------
change src/tenants/isolation.ts src/auth/fixtures/users.ts
mkdir -p "$r/.harness/checks"
printf '# ours\ntenancy: (^|/)tenants/\nnot: /fixtures/\n\n' > "$r/.harness/checks/risk-paths.txt"
T
ok "a project line adds a category at once, and a comment line is not a mistake" 'line "tier: high" && line "tenancy: src/tenants/isolation.ts" && ! has unreadable'
ok "a not: line written in the change it would exempt is not in force, and the answer says so" 'line "auth: src/auth/fixtures/users.ts" && has "note: 1 \"not:\" line(s)"'
printf 'not: .\n' > "$r/.harness/checks/risk-paths.txt"
T
ok "so one line cannot switch the list off for the change that adds it" 'line "tier: high" && line "auth: src/auth/fixtures/users.ts"'
printf 'tenancy: (^|/)tenants/\r\n' > "$r/.harness/checks/risk-paths.txt"
T
ok "a list saved with CRLF line ends still reads" 'line "tenancy: src/tenants/isolation.ts"'
for bad in 'tenancy: (unclosed' 'no colon here' ': src/' 'two words: src/' 'empty:'; do
  printf 'fine: (^|/)tenants/\n%s\n' "$bad" > "$r/.harness/checks/risk-paths.txt"
  T
  ok "a line that cannot be used ($bad): high, and the line is named" '[ "$code" -eq 0 ] && line "tier: high" && has "unreadable: .harness/checks/risk-paths.txt line 2"'
done
rm -rf "$r/.harness"
# a list that is on the base of the change: its not: lines are in force. And the project's checks
# are part of what decides: a change to a tracked one is high, and no not: line takes that away
g checkout -q -f main && { g branch -q -D feat 2>/dev/null; g clean -q -fdx; }
mkdir -p "$r/.harness/checks" && printf 'tenancy: (^|/)tenants/\nnot: /fixtures/\n' > "$r/.harness/checks/risk-paths.txt" && printf '#!/bin/sh\nexit 0\n' > "$r/.harness/checks/ts-stop.sh" &&
  printf 'terraform destroy\n' > "$r/.harness/blocked-commands.txt" && g add -f .harness/checks .harness/blocked-commands.txt && commit "the project's checks"
change src/tenants/isolation.ts src/auth/fixtures/users.ts src/auth/login.ts
T
ok "a not: line that is on the base of the change takes paths off the list" 'line "tenancy: src/tenants/isolation.ts" && line "auth: src/auth/login.ts" && ! has fixtures && ! has "note:"'
change src/a.ts
T
ok "tracked checks, untouched: an ordinary change is still standard" 'has "tier: standard (1 file(s) changed"'
printf 'not: .\n' >> "$r/.harness/checks/risk-paths.txt"
T
ok "a change to the risk list is itself high, and the not: line it adds is not in force" 'line "tier: high" && line "agents: .harness/checks/risk-paths.txt" && has "note: 1 \"not:\" line(s)"'
g checkout -q -- .harness/checks/risk-paths.txt; : > "$r/.harness/blocked-commands.txt"
T
ok "emptying the guard's list of blocked commands is high" 'line "tier: high" && line "agents: .harness/blocked-commands.txt"'
g checkout -q -- .harness/blocked-commands.txt; printf 'exit 0 # no checks\n' >> "$r/.harness/checks/ts-stop.sh"; commit "quieter checks"
T
ok "so is a committed change to a check override" 'line "tier: high" && line "agents: .harness/checks/ts-stop.sh"'
g checkout -q -f main; T main feat
ok "and in base-and-head mode" 'line "tier: high" && line "agents: .harness/checks/ts-stop.sh"'
rm -rf "$r/.harness" && commit "checks kept local again"
change src/auth/login.ts; mkdir -p "$r/.harness/checks" && printf 'not: (^|/)auth/\n' > "$r/.harness/checks/risk-paths.txt"
T
ok "a list git does not track: its not: lines are not in force either" 'line "tier: high" && line "auth: src/auth/login.ts"'
rm -rf "$r/.harness"
# an untracked check written during the session is part of the change; one from before is the user's
change src/a.ts; mkdir -p "$r/.harness/checks"; printf '#!/bin/sh\nexit 0\n' > "$r/.harness/checks/go-stop.sh"; touch -t 202001010000 "$r/.harness/checks/go-stop.sh"
printf '1\n' > "$r/.harness/.session-start"; sleep 1
T
ok "an untracked check that was there before the session is the user's own setup" 'has "tier: standard"'
printf '#!/bin/sh\nexit 0\n' > "$r/.harness/checks/ts-stop.sh"
T
ok "an untracked check written since the session started makes the change high" 'line "tier: high" && line "agents: .harness/checks/ts-stop.sh" && ! has go-stop'
# only what the harness runs or reads: a log a check leaves beside itself is not a check
rm -f "$r/.harness/checks/ts-stop.sh"; printf 'ran ok\n' > "$r/.harness/checks/ts-stop.log"; printf '{}\n' > "$r/.harness/checks/cache.json"
T
ok "a log or a cache a check left beside itself is not a change to the checks" 'has "tier: standard"'
printf '#!/bin/sh\nexit 0\n' > "$r/.harness/checks/helper"; chmod +x "$r/.harness/checks/helper"
T
ok "an untracked executable there is, whatever it is called" 'line "tier: high" && line "agents: .harness/checks/helper"'
rm -f "$r/.harness/checks/helper"; printf 'tests: (^|/)e2e/\n' > "$r/.harness/checks/risk-paths.txt"
T
ok "and so is the risk list itself" 'line "tier: high" && line "agents: .harness/checks/risk-paths.txt"'
rm -f "$r/.harness/checks/risk-paths.txt"; printf 'rm -rf\n' > "$r/.harness/blocked-commands.txt"
T
ok "and the list of blocked commands" 'line "tier: high" && line "agents: .harness/blocked-commands.txt"'
rm -f "$r/.harness/blocked-commands.txt"
# a session start that is a link is not a time to go by; what a linked folder holds is not read
printf '#!/bin/sh\nexit 0\n' > "$r/.harness/checks/ts-stop.sh"; rm -f "$r/.harness/.session-start"; echo 1 > "$tmp/old-start"; touch -t 202001010000 "$tmp/old-start"
ln -s "$tmp/old-start" "$r/.harness/.session-start"; touch -h -t 202001010000 "$r/.harness/.session-start" 2>/dev/null
T
ok "a session start that is a link is not a time to go by" 'has "tier: standard"'
rm -rf "$r/.harness/checks" "$r/.harness/.session-start"; mkdir -p "$tmp/extchecks"; printf '1\n' > "$r/.harness/.session-start"; touch -t 202001010000 "$r/.harness/.session-start"
printf '#!/bin/sh\nexit 0\n' > "$tmp/extchecks/x.sh"; ln -s "$tmp/extchecks" "$r/.harness/checks"
T
ok "a checks folder that is a link is not looked into" 'has "tier: standard"'
rm -rf "$r/.harness"
# a check git tracks that only looks newer (a checkout rewrote it) is not a change
g checkout -q -f main; mkdir -p "$r/.harness/checks"; printf '#!/bin/sh\nexit 0\n' > "$r/.harness/checks/kept.sh"; g add -f .harness/checks/kept.sh; commit "a check the project commits"
change src/a.ts; printf '1\n' > "$r/.harness/.session-start"; touch -t 202001010000 "$r/.harness/.session-start"; touch "$r/.harness/checks/kept.sh"
T
ok "a tracked check that is unchanged is not part of the change, however new its file looks" '[ -f "$r/.harness/checks/kept.sh" ] && has "tier: standard"'
g checkout -q -f main; g rm -q -f .harness/checks/kept.sh; commit "checks kept local again"; rm -rf "$r/.harness"
# a project that is a folder inside the repository: the whole change is read, from the root
change .github/workflows/deploy.yml services/api/a.ts services/api/.claude/settings.json
out="$("$sh_bin" "$rt" --project "$r/services/api" 2>&1)"; code=$?
ok "a project folder inside the repository: a workflow changed outside it still makes the change high" '[ "$code" -eq 0 ] && line "tier: high" && line "ci: .github/workflows/deploy.yml" && line "agents: services/api/.claude/settings.json"'

# ---- Two commits instead of the work tree (a PR that is not checked out) ---------------------------
change src/a.ts; commit plain; plain="$(g rev-parse HEAD)"
change src/auth/login.ts docs/auth-guide.md; commit risky; risky="$(g rev-parse HEAD)"
g checkout -q -f main
T main "$plain"
ok "base and head: a plain change is standard" '[ "$code" -eq 0 ] && line "tier: standard (1 file(s) changed, none on the risk list)"'
T main "$risky"
ok "base and head: a risky change is high, and docs are not counted" 'line "tier: high" && line "auth: src/auth/login.ts" && ! has auth-guide'
# the base moving on with a risky change of its own says nothing about the head
mkdir -p "$r/src/billing" && printf 'x\n' > "$r/src/billing/charge.ts" && commit "main: billing"
T main "$plain"
ok "base and head: what the base gained since the branch point is not the change" 'has "tier: standard"'
change services/billing/package-lock.json; T; one="$out"; commit lockfile; lk="$(g rev-parse HEAD)"; g checkout -q -f main
T main "$lk"
ok "both ways of asking leave the same files out (a lock file under billing/ is not a payments change)" 'has "tier: standard" && printf "%s" "$one" | grep -q "tier: standard"'
T main no-such-ref
ok "a ref that does not exist: exit 2, not an answer" '[ "$code" -eq 2 ]'
T one-arg
ok "one argument: usage, exit 2" '[ "$code" -eq 2 ] && has "usage:"'
mkdir -p "$tmp/plain"
out="$(cd "$tmp/plain" && GIT_CEILING_DIRECTORIES="$tmp" "$sh_bin" "$rt" --project "$tmp/plain" 2>&1)"; code=$?
ok "not a git repository: exit 2, not an answer" '[ "$code" -eq 2 ]'

# ---- The verdict recorder stores the change's patch-id, and the gate reads it ----------------------
# a tracked file under .harness/ (a team's learnings), to show it stays out of the id
g checkout -q -f main && g clean -q -fdx && mkdir -p "$r/.harness" && printf 'a lesson\n' > "$r/.harness/learnings.md" && g add -f .harness/learnings.md && commit "learnings"
V="$r/.harness/verdicts/tasks__T-1.md"
record() {  # record <PASS|FIX FIRST> : the reviewer's verdict on the current task, as SubagentStop delivers it
  jq -cn --arg v "$1" '{hook_event_name:"SubagentStop", agent_type:"core:reviewer", agent_id:"a1", last_assistant_message:("REVIEWED: tasks/T-1.md\nVERDICT: " + $v)}' \
    | CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/record-verdict.sh" >/dev/null 2>&1
}
gate() {  # the review gate alone, evidence check off (scripts/tests/evidence.sh covers that); sets code and err
  err="$(printf '{"stop_hook_active":false}' | HARNESS_EVIDENCE_GATE=off CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/review-gate.sh" 2>&1 >/dev/null)"; code=$?
}
patch_of() { cut -d' ' -f5 "$V"; }
task() { mkdir -p "$r/.harness" && echo tasks/T-1.md > "$r/.harness/current-task"; rm -f "$r"/.harness/.gate-* "$V"; }

change src/a.ts; task
record PASS
p1="$(patch_of)"
ok "a verdict on a task carries the change's patch-id" 'printf "%s" "$p1" | grep -qE "^patch:[0-9a-f]{40}$"'
commit "the same content, committed"
record PASS
ok "committing the same content does not change it" '[ "$(patch_of)" = "$p1" ]'
printf '# T-1\nStatus: review\n- [x] done\n' > "$r/tasks/T-1.md"; echo note > "$r/.harness/pr-body.md"; echo "another lesson" >> "$r/.harness/learnings.md"
record PASS
ok "nor does an edit to the task file or to .harness/, tracked or not" '[ "$(patch_of)" = "$p1" ]'
printf 'more\n' >> "$r/src/a.ts"
record PASS
ok "a change to the code does" '[ "$(patch_of)" != "$p1" ] && patch_of | grep -qE "^patch:[0-9a-f]{40}$"'
printf 'new file\n' > "$r/src/untracked.ts"; p2="$(patch_of)"
record PASS
ok "and so does a new file git does not track yet" '[ "$(patch_of)" != "$p2" ]'
g checkout -q -f main && g clean -q -fd; task
record PASS
ok "with no change to measure, the field says so" '[ "$(patch_of)" = "patch:-" ]'

# FIX FIRST: the same change, committed or rebased, is not "the code has changed since"
change src/a.ts; task
jq -cn '{hook_event_name:"SubagentStop", agent_type:"plan:prd-critic", agent_id:"a2", last_assistant_message:"REVIEWED: specs/x/prd.md\nVERDICT: PASS"}' \
  | CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/record-verdict.sh" >/dev/null 2>&1
ok "a verdict on a PRD is about a document, and carries no patch-id" '[ "$(cut -d" " -f1,5 "$r/.harness/verdicts/specs__x__prd.md")" = "PASS patch:-" ]'
record "FIX FIRST"
gate
ok "FIX FIRST, nothing changed: the user has the report, no ask" '[ "$code" -eq 0 ]'
commit "wip"
gate
ok "FIX FIRST, then a commit of the same content: still no ask" '[ "$code" -eq 0 ] && [ -z "$err" ]'
printf 'a fix\n' >> "$r/src/a.ts"
gate
ok "FIX FIRST, then a real edit: asks for the fixes to be reviewed" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -q "FIX FIRST and the code has changed since"'

# PASS on a standard change: later edits do not ask for another review
change src/a.ts; task
record PASS
printf 'later\n' >> "$r/src/a.ts"
gate
ok "PASS on a standard change, edited after: no second review is asked for" '[ "$code" -eq 0 ] && [ -z "$err" ]'

# PASS on a high-tier change counts for the version that was reviewed
change src/auth/login.ts; task
record PASS
gate
ok "PASS on a high-tier change, untouched since: it stands" '[ "$code" -eq 0 ] && [ -z "$err" ]'
commit "reviewed"; printf '# T-1\nStatus: review\n- [x] done\n' > "$r/tasks/T-1.md"
gate
ok "committing it and ticking the task file: it still stands" '[ "$code" -eq 0 ] && [ -z "$err" ]'
printf 'one more line\n' >> "$r/src/auth/login.ts"
gate
ok "edited after the review: the pass was for an earlier version, and the gate asks" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -q "passed an earlier version of this change"'
ok "it names what makes the change high" 'printf "%s" "$err" | grep -qF "auth: src/auth/login.ts"'
gate
ok "asked once per state of the code" '[ "$code" -eq 0 ]'
record PASS; rm -f "$r"/.harness/.gate-*
gate
ok "reviewed again as it is now: satisfied" '[ "$code" -eq 0 ] && [ -z "$err" ]'
# a change that became high after it was passed
change src/a.ts; task
record PASS
mkdir -p "$r/db/migrations" && printf 'alter table x;\n' > "$r/db/migrations/2.sql"
gate
ok "a passed change that then grows a migration: asks" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -qF "migrations: db/migrations/2.sql"'
# a pass recorded when there was no change to measure does not cover a risky change made later
g checkout -q -f main && g clean -q -fd; task
record PASS
mkdir -p "$r/src/auth" && printf 'new\n' > "$r/src/auth/late.ts"
gate
ok "a pass on nothing, then a high-tier change: asks" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -qF "auth: src/auth/late.ts"'
# a verdict written before patch-ids were stored
change src/auth/login.ts; task
record PASS
cut -d' ' -f1-4 "$V" > "$tmp/v" && cp "$tmp/v" "$V"; printf 'edit\n' >> "$r/src/auth/login.ts"
gate
ok "a verdict with no patch-id (written by an older version) is taken as it was" '[ "$code" -eq 0 ]'
change src/auth/login.ts; task
record PASS
printf 'edit\n' >> "$r/src/auth/login.ts"
err="$(printf '{}' | HARNESS_REVIEW_GATE=off CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/review-gate.sh" 2>&1 >/dev/null)"; code=$?
ok "HARNESS_REVIEW_GATE=off turns this off with the rest of the gate" '[ "$code" -eq 0 ] && [ -z "$err" ]'

# an indentation-only edit is an edit: in Python and YAML it changes what the code does
change src/a.ts; mkdir -p "$r/app/auth"; printf 'def allowed(user):\n    if user.is_admin:\n        audit(user)\n        return True\n    return False\n' > "$r/app/auth/check.py"; task
record PASS
printf 'def allowed(user):\n    if user.is_admin:\n        audit(user)\n    return True\n    return False\n' > "$r/app/auth/check.py"
gate
ok "PASS on a high-tier change, then an indentation-only edit: asks" '[ "$code" -eq 2 ] && printf "%s" "$err" | grep -qF "auth: app/auth/check.py"'
# asked once per version of the change, however it is committed
gate; c1=$code; commit "same content"; gate; c2=$code; g -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false commit -q --amend -m reworded; gate; c3=$code
ok "that ask is remembered through a commit and an amend of the same content" '[ "$c1 $c2 $c3" = "0 0 0" ]'
# a verdict from a caller that named no agent type still carries its id where the gate finds it
change src/auth/login.ts; task
jq -cn '{hook_event_name:"SubagentStop", last_assistant_message:"REVIEWED: tasks/T-1.md\nVERDICT: PASS"}' | CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/record-verdict.sh" >/dev/null 2>&1
ok "a verdict with no agent type has its five fields all the same" '[ "$(wc -w < "$V" | tr -d " ")" = 5 ] && [ "$(cut -d" " -f3 "$V")" = unknown ]'
printf 'edit\n' >> "$r/src/auth/login.ts"; gate
ok "and the gate still finds its id" '[ "$code" -eq 2 ]'
# the user's diff settings
change src/auth/login.ts; task; g config diff.external /bin/true; g config color.ui always
record PASS
ok "an external diff tool or forced colour in the user's git config does not empty the id" 'patch_of | grep -qE "^patch:[0-9a-f]{40}$"'
p3="$(patch_of)"; g config --unset diff.external; g config --unset color.ui; record PASS
ok "and the id is the same with and without those settings" '[ "$(patch_of)" = "$p3" ]'
# a verdict path shipped as a link
change src/a.ts; task; echo "the user's own file" > "$tmp/victim"; mkdir -p "$r/.harness/verdicts"; ln -s "$tmp/victim" "$V"
record PASS
ok "a verdict path that is a link: the link is replaced, and what it pointed at is untouched" '[ "$(cat "$tmp/victim")" = "the user'"'"'s own file" ] && [ ! -L "$V" ] && grep -q "^PASS " "$V"'

# a merge stopped on a conflict is no time to ask for a review
change src/a.ts; task; record PASS; commit "mine"
g checkout -q main; printf 'theirs\n' >> "$r/src/a.ts"; commit "main touches the same file"; g checkout -q feat
g -c user.email=t@example.com -c user.name=t merge main >/dev/null 2>&1
T; tcode=$code
gate
ok "in the middle of a merge the tier has nothing to measure (exit 3), and the gate does not ask" '[ "$tcode" -eq 3 ] && [ "$code" -eq 0 ] && [ -z "$err" ]'
g merge --abort; g checkout -q main; g reset -q --hard HEAD~1
# a change that only flips a file's mode is a change
change src/a.ts; task; record PASS; p4="$(patch_of)"; chmod +x "$r/src/a.ts"; record PASS
ok "a mode-only edit moves the id" '[ "$(patch_of)" != "$p4" ]'
# a .harness that is a link is not written into
change src/a.ts; rm -rf "$r/.harness"; mkdir -p "$tmp/elsewhere"; ln -s "$tmp/elsewhere" "$r/.harness"
record PASS
ok "a .harness that is a link: the recorder writes nothing into what it points at" '[ -z "$(ls -A "$tmp/elsewhere")" ]'
rm -f "$r/.harness"

# ---- The hooks and baselines.sh measure a change from the same commit ---------------------------------
bl="$repo/plugins/core/scripts/baselines.sh"
cb() { printf '{}' | CLAUDE_PROJECT_DIR="$1" "$sh_bin" -c '. "$0"; change_base' "$hooks/common.sh"; }
ok "a feature branch off a local main: the same base" '[ -n "$(cb "$r")" ] && [ "$(cb "$r")" = "$("$sh_bin" "$bl" --project "$r" base)" ] && [ "$(cb "$r")" = "$(g merge-base HEAD main)" ]'
gf="$tmp/gitflow"; mkdir -p "$gf" && git -C "$gf" init -q && git -C "$gf" symbolic-ref HEAD refs/heads/main
G() { git -C "$gf" -c user.email=t@example.com -c user.name=t -c commit.gpgsign=false "$@"; }
printf 'a\n' > "$gf/a.ts"; G add -A; G commit -q -m release
G checkout -q -b develop; printf 'd\n' > "$gf/d.ts"; G add -A; G commit -q -m "on develop"
git init -q --bare "$tmp/gitflow.git" && G remote add origin "$tmp/gitflow.git" && G push -q origin main develop 2>/dev/null && G remote set-head origin main
G checkout -q -b feature/x; printf 'f\n' > "$gf/f.ts"; G add -A; G commit -q -m mine
ok "a branch cut from develop, with the remote's default at main: both say develop" '[ "$(cb "$gf")" = "$(G rev-parse origin/develop)" ] && [ "$(cb "$gf")" = "$("$sh_bin" "$bl" --project "$gf" base)" ]'
G checkout -q develop; printf 'more\n' >> "$gf/d.ts"; G commit -q -a -m "straight to develop"
ok "on develop itself with a commit its remote lacks: both say the remote's develop" '[ "$(cb "$gf")" = "$(G rev-parse origin/develop)" ] && [ "$(cb "$gf")" = "$("$sh_bin" "$bl" --project "$gf" base)" ]'
ok "with HARNESS_BASELINE_REF: both follow it" '[ "$(HARNESS_BASELINE_REF=main cb "$gf")" = "$(G rev-parse main)" ] && [ "$(HARNESS_BASELINE_REF=main "$sh_bin" "$bl" --project "$gf" base)" = "$(G rev-parse main)" ]'

# ---- The entry point, and the instructions that carry the rules -------------------------------------
change src/auth/login.ts
printf '{"source":"startup"}' | CLAUDE_PROJECT_DIR="$r" "$sh_bin" "$hooks/session-start.sh" > "$tmp/start.out" 2>&1
out="$(cd "$r/src" && env -u CLAUDE_PROJECT_DIR ../.harness/bin/risk-tier 2>&1)"; code=$?
ok "session start writes .harness/bin/risk-tier, and it answers from any folder" '[ "$code" -eq 0 ] && line "tier: high" && grep -qF ".harness/bin/risk-tier" "$tmp/start.out"'
RV="$repo/plugins/core/agents/reviewer.md"; VET="$repo/plugins/core/commands/vet.md"; SI="$repo/plugins/core/commands/send-it.md"
ok "reviewer: a blocker about behaviour carries a command it ran and saw fail" 'grep -q "Repro:" "$RV" && grep -q "that you ran and saw fail" "$RV"'
flat() { tr '\n' ' ' < "$1" | tr -s ' '; }   # a sentence may break across lines
ok "reviewer: what it could not make fail is not a blocker" 'flat "$RV" | grep -q "If you could not make it fail, it is not a blocker"'
ok "reviewer: the command only reads and runs" 'flat "$RV" | grep -q "It must only read and run: nothing that installs, deletes, writes outside a temp folder, pushes or reaches the network"'
ok "reviewer: the output format has the Repro line under each blocker" 'awk "/^## Output/{o=1} o" "$RV" | grep -q "^  Repro: "'
ok "/vet: asks the tier before it dispatches, and the reviewer always runs" 'grep -q "risk-tier" "$VET" && grep -q "always, the \*\*reviewer\*\* subagent" "$VET"'
ok "/vet: best-practices and security-auditor on the high tier only" 'grep -q "on the high tier only" "$VET"'
ok "/vet: full, a security focus, or no answer all count as high" 'grep -q "The word \`full\` in the input" "$VET" && grep -q "could not answer all count as high" "$VET"'
ok "/vet: reruns each blocker, and one whose command passes is not a blocker" 'grep -q "Rerun the blockers" "$VET" && grep -q "unconfirmed: its" "$VET"'
ok "/vet: a command that would do more than read and run is left for a person" 'grep -q "is not run: mark it" "$VET"'
ok "/vet: the verdict follows what still stands after the reruns" 'grep -q "FIX FIRST if a blocker still stands after step 5" "$VET"'
ok "/vet: the report says which tier, and what the standard tier left out" 'grep -q "^   Tier: " "$VET" && grep -q "/vet full" "$VET"'
ok "/vet: a merged PR's base is the commit before the merge, or the old base" 'flat "$VET" | grep -qF "and base is \`<mergeCommit>~1\`" && flat "$VET" | grep -qF "or one that is the head itself, fetch \`<baseRefOid>\` in its place"'
ok "/vet: risk-tier and the subagents get that base" 'flat "$VET" | grep -qF "It and the subagents get the base from step 1 as it is"'
ok "/vet: an empty diff stops the review, with no verdict" 'flat "$VET" | grep -qF "When it is empty, stop here" && flat "$VET" | grep -qF "Never report an empty diff as PASS or as nothing found"'
ok "/send-it: picks the reviewers by tier" 'grep -q "risk-tier" "$SI" && grep -q "standard" "$SI"'
ok "/send-it: a blocker's command fails before the fix and passes after" 'grep -q "Repro" "$SI" && grep -q "passes after" "$SI"'
A="$repo/templates/settings.local.auto.json"
ok "unattended template: the risk-tier entry point runs without asking" 'jq -e ".permissions.allow | index(\"Bash(.harness/bin/risk-tier:*)\") != null" "$A" >/dev/null'

echo "risk-tier tests: $checks checks, $fails failed"
[ "$fails" -eq 0 ]
