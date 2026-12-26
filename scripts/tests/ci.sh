#!/usr/bin/env bash
# Fixture test for the repo's own CI: scripts/lint.sh fails on a shellcheck finding and passes a
# clean script, and .github/workflows/validate.yml runs both checks once on every push, and on pull
# requests from forks, with a pinned action and read-only permissions. The lint checks are skipped
# where shellcheck is not installed.
# Run by scripts/validate.sh. Exit 0 = all pass, 1 = a check failed.
# shellcheck disable=SC2034  # out and code are read inside the eval'd checks
set -uo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
sh_bin=bash; [ -x /bin/bash ] && sh_bin=/bin/bash
tmp="$(mktemp -d "${TMPDIR:-/tmp}/ci-test.XXXXXX")" || exit 1
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
fails=0; checks=0
# pipefail is off while a check runs: with it on, `printf ... | grep -q x` fails when grep finds x
# and leaves before printf has written its last line, which happens on a busy machine.
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; fails=$((fails + 1)); }; }

if command -v shellcheck >/dev/null; then
  printf '#!/usr/bin/env bash\necho "$(dirname "$0")"\n' > "$tmp/clean.sh"
  printf '#!/usr/bin/env bash\nfor f in $(ls); do echo $f; done\nunused=1\n' > "$tmp/warn.sh"
  out="$("$sh_bin" "$repo/scripts/lint.sh" "$tmp/clean.sh" 2>&1)"; code=$?
  ok "lint: a clean script passes" '[ "$code" -eq 0 ] && printf "%s" "$out" | grep -q "1 script(s) clean"'
  out="$("$sh_bin" "$repo/scripts/lint.sh" "$tmp/warn.sh" 2>&1)"; code=$?
  ok "lint: a warning fails" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "SC2034"'
  out="$("$sh_bin" "$repo/scripts/lint.sh" "$tmp/clean.sh" "$tmp/warn.sh" 2>&1)"; code=$?
  ok "lint: one bad script among several fails the run" '[ "$code" -eq 1 ]'
else
  echo "ci: shellcheck not installed, lint checks skipped"
fi
# Without shellcheck the lint must say so, not pass.
nosc="$tmp/bin"; mkdir -p "$nosc"
for t in dirname find sort sed; do p="$(command -v "$t")" && ln -s "$p" "$nosc/$t"; done
out="$(PATH="$nosc" "$sh_bin" "$repo/scripts/lint.sh" "$tmp/clean.sh" 2>&1)"; code=$?
ok "lint: no shellcheck is exit 2, never a pass" '[ "$code" -eq 2 ] && printf "%s" "$out" | grep -q "not installed"'

W="$repo/.github/workflows/validate.yml"
ok "workflow: exists" '[ -f "$W" ]'
ok "workflow: starts on every push and pull request, with no branch filter" 'grep -qE "^  push:[[:space:]]*$" "$W" && grep -qE "^  pull_request:[[:space:]]*$" "$W" && ! grep -qE "^[[:space:]]+(branches|paths)(-ignore)?:" "$W"'
once="if: github.event_name == 'push' || github.event.pull_request.head.repo.full_name != github.repository"
ok "workflow: a push is checked once: only a fork's pull request runs besides the push" '[ "$(grep -cE "^    if:" "$W")" -eq 1 ] && grep -qxF "    $once" "$W"'
ok "workflow: runs scripts/validate.sh" 'grep -qE "^[[:space:]]+run: scripts/validate\.sh[[:space:]]*$" "$W"'
ok "workflow: runs scripts/lint.sh" 'grep -qE "^[[:space:]]+run: scripts/lint\.sh[[:space:]]*$" "$W"'
ok "workflow: no step is allowed to fail quietly" '! grep -qE "continue-on-error|\|\|[[:space:]]*true" "$W"'
ok "workflow: every action is pinned to a commit" '[ "$(grep -cE "^[[:space:]]+-?[[:space:]]*uses:" "$W")" -ge 1 ] && ! grep -E "^[[:space:]]+-?[[:space:]]*uses:" "$W" | grep -qvE "@[0-9a-f]{40}([[:space:]]|$)"'
ok "workflow: the token is read-only" 'grep -qE "^permissions:" "$W" && grep -qE "^  contents: read" "$W" && ! grep -qE ": write" "$W"'
ok "workflow: Linux and macOS (bash 3.2)" 'grep -qE "^        os: \[ubuntu-latest, macos-[a-z0-9-]+\]$" "$W"'

if [ "$fails" -gt 0 ]; then echo "ci: $fails of $checks checks failed"; exit 1; fi
echo "ci: $checks checks passed"
