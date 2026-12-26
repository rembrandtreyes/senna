#!/usr/bin/env bash
# Fixture test for plugins/core/scripts/anchor-check.sh: a review finding's path:line must exist and
# its quoted code must be at that line (within 3), in the work tree or at a commit; and /vet and the
# reviewer carry the rule. Throwaway repos only; no model. Run by scripts/validate.sh. Exit 0 = all pass.
# shellcheck disable=SC2034,SC2016  # out and code are read in eval'd checks; fixture text holds backticks
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES CLAUDE_PROJECT_DIR
repo="$(cd "$(dirname "$0")/../.." && pwd)"
ac="$repo/plugins/core/scripts/anchor-check.sh"
sh_bin=bash; [ -x /bin/bash ] && sh_bin=/bin/bash
tmp="$(mktemp -d "${TMPDIR:-/tmp}/anchor-check-test.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
fails=0; checks=0
# Git reads an ignore file in XDG_CONFIG_HOME (or ~/.config) even so: an empty folder has none.
mkdir "$tmp/xdg"; export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$tmp/xdg"
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; fails=$((fails + 1)); }; }
st() { grep -F -- "$1" <<<"$out" | cut -f1 | head -n 1; }   # the status printed for an anchor

r="$tmp/my repo"; mkdir -p "$r/src/app/(auth)/login" "$r/app"
git -C "$r" init -q && git -C "$r" symbolic-ref HEAD refs/heads/main || exit 1
cat > "$r/src/auth.ts" <<'EOF'
import { timingSafeEqual } from "./crypto";

export function check(header: string | null, secret: string | undefined): boolean {
  const expected = `Bearer ${secret}`;
  if (!secret || !header || !timingSafeEqual(header, expected)) {
    return false;
  }
  return true;
}
EOF
printf 'export default function Page() {\n  return null;\n}\n' > "$r/src/app/(auth)/login/page.tsx"
printf 'line one\n' > "$r/app/x.ts"
mkdir -p "$r/src/app/api/a" "$r/src/app/api/b"
printf 'export async function GET() {\n  return Response.json({ a: 1 });\n}\n' > "$r/src/app/api/a/route.ts"
printf 'export async function GET() {\n  return Response.json({ b: 2 });\n}\n' > "$r/src/app/api/b/route.ts"
git -C "$r" add -A && git -C "$r" -c user.email=t@example.com -c user.name=t commit -qm base || exit 1
base="$(git -C "$r" rev-parse HEAD)"
A() { out="$(cd "$r" && "$sh_bin" "$ac" "$@" 2>&1)"; code=$?; }

# ---- Each status ----------------------------------------------------------------------------------
cat > "$tmp/report.md" <<'EOF'
## Review
**Blockers:**
- `src/auth.ts:5`: the guard is fine here: real finding with an exact quote
  Quote: `if (!secret || !header || !timingSafeEqual(header, expected)) {`
  Repro: none: an environment check
- src/auth.ts:7: a quote one line away still counts
  Quote: `return true;`
- `src/auth.ts:5`: whitespace in the quote does not matter
  Quote: `if (!secret   ||  !header`
**Should fix:**
- `src/auth.ts:42`: points past the end of the file
  Quote: `return maybe;`
- `src/auth.ts:42`: past the end, but the quoted code is in the file
  Quote: `return false;`
- `src/nope.ts:3`: names a file that does not exist
- `src/auth.ts:2`: the quote is nowhere in the file
  Quote: `return secret.length > 0;`
- `src/auth.ts:2`: the quoted code is further down the file
  Quote: `return true;`
- `src/auth.ts:8`: no quote at all
- `src/auth.ts:3`: a two-character quote is no quote
  Quote: `{}`
- `src/app/(auth)/login/page.tsx:2`: a Next.js route group path
  Quote: "return null;"
- A finding with no location is not a finding to check
EOF
A "$tmp/report.md"
ok "exit 1 when a location does not check out" '[ "$code" -eq 1 ]'
ok "an exact quote on the line: ok" '[ "$(st "the guard is fine here")" = ok ]'
ok "a quote within 3 lines: ok" '[ "$(st "one line away")" = ok ]'
ok "whitespace is collapsed: ok" '[ "$(st "whitespace in the quote")" = ok ]'
ok "a line past the end: no-line" '[ "$(st "points past the end")" = no-line ]'
ok "past the end, quote in the file: relocated to its line" 'grep -qF "relocated	src/auth.ts:6	" <<<"$out" && [ "$(st "past the end, but")" = relocated ]'
ok "a missing file: no-file" '[ "$(st "does not exist")" = no-file ]'
ok "a quote nowhere in the file: quote-mismatch" '[ "$(st "nowhere in the file")" = quote-mismatch ]'
ok "a quote further down: relocated to the nearest line that has it" 'grep -qF "relocated	src/auth.ts:8	" <<<"$out" && [ "$(st "further down the file")" = relocated ]'
ok "no quote: no-quote (not a failure)" '[ "$(st "no quote at all")" = no-quote ]'
ok "a quote under 4 characters: no-quote" '[ "$(st "two-character quote")" = no-quote ]'
ok "a path with parentheses, a double-quoted quote: ok" '[ "$(st "route group path")" = ok ]'
ok "a bullet with no path:line is not counted" '! grep -qF "no location" <<<"$out" && grep -qF "11 finding(s), 3 whose location did not check out" <<<"$out"'

# ---- Every location good: exit 0 ------------------------------------------------------------------
printf -- '- `src/auth.ts:4`: fine\n  Quote: `const expected = `\n- `app/x.ts:1`: fine, no quote\n' > "$tmp/good.md"
A "$tmp/good.md"
ok "all good (ok or no-quote): exit 0" '[ "$code" -eq 0 ] && grep -qF "2 finding(s), 0 whose" <<<"$out"'
out="$(cd "$r" && "$sh_bin" "$ac" < "$tmp/good.md" 2>&1)"; code=$?
ok "the report can come on stdin" '[ "$code" -eq 0 ] && grep -qF "2 finding(s)" <<<"$out"'

# ---- A nested bullet belongs to the finding above it -----------------------------------------------
printf -- '- `src/auth.ts:5`: top finding\n  - a detail that cites src/auth.ts:99 in passing\n  Quote: `timingSafeEqual(header, expected)`\n' > "$tmp/nested.md"
A "$tmp/nested.md"
ok "a nested bullet is part of its finding, not a finding" '[ "$code" -eq 0 ] && grep -qF "1 finding(s), 0 whose" <<<"$out" && [ "$(st "top finding")" = ok ]'

# ---- Text after the quote's closing backticks is not part of the quote -----------------------------
cat > "$tmp/trailing.md" <<'EOF'
- `src/auth.ts:8`: a note after the quote on the same line
  Quote: `return true;` · found by lines-1 and state
- `src/auth.ts:27`: a sentence after the quote
  Quote: `if (!secret || !header`. Found by state.
- `src/auth.ts:4`: a double-backtick quote holding backticks, then a note
  Quote: ``const expected = `Bearer ${secret}`;`` · Checked: real
- `src/auth.ts:5`: the quote is still checked after the note is cut off
  Quote: `return secret.length > 0;` · found by claims
- `src/auth.ts:5`: an ellipsis marks a partial quote
  Quote: `… !timingSafeEqual(header, expected)) {`
- `src/auth.ts:4`: three dots at the end mark one too
  Quote: `const expected = ...`
EOF
A "$tmp/trailing.md"
ok "an ellipsis at the start of a quote: ok" '[ "$(st "an ellipsis marks")" = ok ]'
ok "three dots at the end of a quote: ok" '[ "$(st "three dots at the end")" = ok ]'
ok "a note after the closing backtick: ok" '[ "$(st "a note after the quote")" = ok ]'
ok "a sentence after the closing backtick: relocated to the quoted line" 'grep -qF "relocated	src/auth.ts:5	" <<<"$out" && [ "$(st "a sentence after the quote")" = relocated ]'
ok "a double-backtick quote that holds backticks: ok" '[ "$(st "double-backtick quote")" = ok ]'
ok "a wrong quote followed by a note: still quote-mismatch" '[ "$(st "still checked after")" = quote-mismatch ] && grep -qF "6 finding(s), 1 whose" <<<"$out"'

# ---- A short path: the files whose paths end with it ----------------------------------------------
cat > "$tmp/short.md" <<'EOF'
- `route.ts:2`: a bare name; the quote says which file
  Quote: `return Response.json({ b: 2 });`
- `b/route.ts:2`: the tail of a path
  Quote: `Response.json({ b: 2 })`
- `route.ts:2`: a bare name that two files have, with no quote
- `route.ts:2`: a bare name whose quote neither file has
  Quote: `return Response.json({ c: 3 });`
- `ute.ts:2`: part of a name is not the end of a path
  Quote: `return Response.json({ b: 2 });`
- the guard (auth.ts:5) is where the check lives
  Quote: `timingSafeEqual(header, expected)`
- `src/auth.ts:20`: a quote found twice is placed at the nearer line
  Quote: `return`
EOF
A "$tmp/short.md"
ok "a bare name: resolved to the file that has the quote" 'grep -qF "ok	src/app/api/b/route.ts:2	" <<<"$out" && [ "$(st "the quote says which file")" = ok ]'
ok "the tail of a path: resolved" '[ "$(st "the tail of a path")" = ok ] && [ "$(grep -F "the tail of a path" <<<"$out" | cut -f2)" = src/app/api/b/route.ts:2 ]'
ok "a bare name two files have, no quote: no-quote, left as written" '[ "$(st "two files have")" = no-quote ] && [ "$(grep -F "two files have" <<<"$out" | cut -f2)" = route.ts:2 ]'
ok "a bare name whose quote neither file has: quote-mismatch" '[ "$(st "neither file has")" = quote-mismatch ]'
ok "part of a name does not match: no-file" '[ "$(st "part of a name")" = no-file ]'
ok "a ( before the name is not part of it" '[ "$(st "where the check lives")" = ok ] && [ "$(grep -F "where the check lives" <<<"$out" | cut -f2)" = src/auth.ts:5 ]'
ok "a quote found twice: relocated to the nearer line" 'grep -qF "relocated	src/auth.ts:8	" <<<"$(grep -F "found twice" <<<"$out")"'
ok "a short path: exit 1 for the two failures only" '[ "$code" -eq 1 ] && grep -qF "7 finding(s), 2 whose" <<<"$out"'
A --ref "$base" "$tmp/short.md"
ok "--ref: a bare name resolves at the commit" '[ "$(st "the quote says which file")" = ok ] && [ "$(st "part of a name")" = no-file ]'

# ---- --ref reads the commit, not the work tree -----------------------------------------------------
printf 'changed\n' > "$r/app/x.ts"
printf -- '- `app/x.ts:1`: about the committed line\n  Quote: `line one`\n' > "$tmp/ref.md"
A --ref "$base" "$tmp/ref.md"
ok "--ref: checked against the commit" '[ "$code" -eq 0 ] && [ "$(st "committed line")" = ok ]'
A "$tmp/ref.md"
ok "no --ref: checked against the work tree" '[ "$code" -eq 1 ] && [ "$(st "committed line")" = quote-mismatch ]'
A --ref nosuchcommit "$tmp/ref.md"
ok "an unknown --ref: exit 2" '[ "$code" -eq 2 ]'

# ---- Escaped backticks, and paths with .. ------------------------------------------------------------
cat > "$tmp/esc.md" <<'EOR'
- `src/auth.ts:4`: backticks escaped inside the quote
  Quote: `const expected = \`Bearer ${secret}\`;`
- `src/auth.ts:4`: escaped, with a note after the quote
  Quote: `const expected = \`Bearer ${secret}\`;` · found by state
- `src/auth.ts:4`: escaped, and not the code
  Quote: `const expected = \`Basic ${secret}\`;`
- `src/app/../auth.ts:9`: a path that goes up and down again
  Quote: `return true;`
- `src/nope/nope/../../auth.ts:9`: through folders that are not there
  Quote: `return true;`
- `../outside.ts:1`: leads out
- `../src/auth.ts:9`: goes up past the root, to a name the repository has
  Quote: `return true;`
EOR
echo outside > "$tmp/outside.ts"; cp "$r/src/auth.ts" "$tmp/auth.saved"; git -C "$r" show "$base:src/auth.ts" > "$r/src/auth.ts"
A "$tmp/esc.md"
ok "a quote with escaped backticks: ok" '[ "$(st "escaped inside the quote")" = ok ]'
ok "the same with a note after it: ok" '[ "$(st "with a note after the quote")" = ok ]'
ok "escaped backticks do not excuse invented code: quote-mismatch" '[ "$(st "and not the code")" = quote-mismatch ]'
ok "a path with ..: checked and printed as the file it names" 'grep -qF "ok	src/auth.ts:9	\`src/app/.." <<<"$out" && [ "$(st "folders that are not there")" = ok ]'
ok "a path out of the repository: no-file" '[ "$(st "leads out")" = no-file ] && [ "$(st "goes up past the root")" = no-file ]'
cp "$tmp/auth.saved" "$r/src/auth.ts"

# ---- A project in a subfolder: paths from the repository root, or from the project ----------------
printf -- '- `x.ts:1`: named from the project folder\n  Quote: `changed`\n- `app/x.ts:1`: named from the root\n  Quote: `changed`\n' > "$tmp/sub.md"
out="$("$sh_bin" "$ac" --project "$r/app" "$tmp/sub.md" 2>&1)"; code=$?
ok "subfolder project: both ways of naming a path check out" '[ "$code" -eq 0 ] && [ "$(st "from the project folder")" = ok ] && [ "$(st "from the root")" = ok ]'

# ---- Not a repository -------------------------------------------------------------------------------
mkdir -p "$tmp/plain"; out="$("$sh_bin" "$ac" --project "$tmp/plain" "$tmp/good.md" 2>&1)"; code=$?
ok "not a git repository: exit 2" '[ "$code" -eq 2 ]'

# ---- The callers carry the rule ----------------------------------------------------------------------
rv="$repo/plugins/core/agents/reviewer.md"; vet="$repo/plugins/core/commands/vet.md"
ok "the reviewer quotes the line of each blocker and should-fix" 'grep -qF "Quote: \`<the code at that line" "$rv"'
ok "/vet runs anchor-check, lists what it drops, reads a relocated finding at its new line" 'grep -qF "anchor-check.sh" "$vet" && grep -qF "Dropped:" "$vet" && grep -qF "\`relocated\` means" "$vet"'
bp="$repo/plugins/core/agents/best-practices.md"; sa="$repo/plugins/ops/agents/security-auditor.md"
ok "best-practices quotes its findings and counts lines in the file, not the diff" 'grep -qF "Quote: \`<the code at that line" "$bp" && grep -qF "not the" "$bp" && grep -qF "diff file" "$bp"'
ok "the security-auditor quotes each finding's line" 'grep -qF "Quote:" "$sa"'
ok "/send-it checks the reviewer's locations before fixing" 'grep -qF "anchor-check.sh" "$repo/plugins/core/commands/send-it.md"'

echo "anchor-check: $checks checks, $fails failed"
[ "$fails" -eq 0 ]
