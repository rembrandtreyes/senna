#!/usr/bin/env bash
# Fixture test for scripts/check-names.sh: a plugin command or skill named like a Claude Code
# built-in fails validation, a known collision only warns, and a stale known entry fails. Builds
# throwaway plugin folders; also runs the check on this repo's own plugins.
# Run by scripts/validate.sh. Exit 0 = all pass, 1 = a check failed.
# shellcheck disable=SC2034  # out and code are read inside the eval'd checks
set -uo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
check="$repo/scripts/check-names.sh"
sh_bin=bash; [ -x /bin/bash ] && sh_bin=/bin/bash
tmp="$(mktemp -d "${TMPDIR:-/tmp}/check-names-test.XXXXXX")" || exit 1
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
fails=0; checks=0
# pipefail is off while a check runs: with it on, `printf ... | grep -q x` fails when grep finds x
# and leaves before printf has written its last line, which happens on a busy machine.
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; fails=$((fails + 1)); }; }
# run <plugins-dir> [known-file] : sets out and code
run() { out="$("$sh_bin" "$check" "$1" "$tmp/builtins.txt" "${2:-$tmp/none.txt}" 2>&1)"; code=$?; }
skill() { mkdir -p "$1" && printf -- '---\nname: %s\ndescription: x\n---\nbody\n' "$2" > "$1/SKILL.md"; }
printf '# a comment\nship\nverify\nfeedback\n' > "$tmp/builtins.txt"

# Names nothing built in uses.
P="$tmp/clean"; mkdir -p "$P/core/commands"; echo x > "$P/core/commands/send-it.md"
skill "$P/core/skills/adopt" adopt
run "$P"
ok "clean plugins: exit 0, nothing printed" '[ "$code" -eq 0 ] && [ -z "$out" ]'
echo x > "$P/core/commands/shipment.md"; skill "$P/core/skills/verify-app" verify-app
run "$P"
ok "a name that only starts like a built-in passes" '[ "$code" -eq 0 ]'

# A command file named like a built-in.
P="$tmp/cmd"; mkdir -p "$P/core/commands"; echo x > "$P/core/commands/ship.md"
run "$P"
ok "colliding command: exit 1" '[ "$code" -eq 1 ]'
ok "colliding command: named with its plugin" 'printf "%s" "$out" | grep -q "^FAIL: command .ship. in plugin .core."'

P="$tmp/cmdfm"; mkdir -p "$P/core/commands"; printf -- '---\nname: verify\ndescription: x\n---\nbody\n' > "$P/core/commands/check-app.md"
run "$P"
ok "command renamed to a built-in by its frontmatter: exit 1" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "^FAIL: command .verify. in plugin .core."'

# A skill folder named like a built-in, and one whose frontmatter name is.
P="$tmp/dir"; skill "$P/plan/skills/verify" check-the-app
run "$P"
ok "colliding skill folder: exit 1" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "skill .verify. in plugin .plan."'
P="$tmp/fm"; skill "$P/plan/skills/review-notes" '"feedback"'
run "$P"
ok "colliding frontmatter name (quoted): exit 1" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "skill .feedback. in plugin .plan."'
mkdir -p "$tmp/body/plan/skills/notes"; printf -- '---\nname: notes\ndescription: x\n---\nname: ship\n' > "$tmp/body/plan/skills/notes/SKILL.md"
run "$tmp/body"
ok "a name: line in the body is not the skill's name" '[ "$code" -eq 0 ]'
P="$tmp/both"; skill "$P/plan/skills/feedback" feedback
run "$P"
ok "folder and frontmatter the same: reported once" '[ "$(printf "%s\n" "$out" | grep -c "^FAIL")" -eq 1 ]'

# Known collisions warn; anything else still fails; a stale entry fails.
printf '# why\nplan/feedback\tthe owner picks the new name\n' > "$tmp/known.txt"
run "$P" "$tmp/known.txt"
ok "known collision: exit 0 with a warning" '[ "$code" -eq 0 ] && printf "%s" "$out" | grep -q "^WARN: known collision: skill .feedback. in plugin .plan."'
mkdir -p "$P/core/commands"; echo x > "$P/core/commands/ship.md"
run "$P" "$tmp/known.txt"
ok "a new collision beside a known one: exit 1" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "^FAIL: command .ship."'
run "$tmp/clean" "$tmp/known.txt"
ok "stale known entry: exit 1" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "plan/feedback is in known.txt but no longer collides"'
skill "$tmp/other/core/skills/feedback" feedback
run "$tmp/other" "$tmp/known.txt"
ok "a known entry covers its own plugin only" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -q "^FAIL: skill .feedback. in plugin .core."'

# Missing inputs are failures, not passes.
out="$("$sh_bin" "$check" "$tmp/clean" "$tmp/no-such-list.txt" 2>&1)"; code=$?
ok "no built-in list: exit 1" '[ "$code" -eq 1 ]'
out="$("$sh_bin" "$check" "$tmp/no-such-dir" "$tmp/builtins.txt" 2>&1)"; code=$?
ok "no plugins dir: exit 1" '[ "$code" -eq 1 ]'

# This repo: no new collision, the shipped list has the names that bit us, and /send-it is free.
out="$("$sh_bin" "$check" 2>&1)"; code=$?
ok "this repo: no new collision" '[ "$code" -eq 0 ]'
ok "this repo: no command or skill is named ship" '[ ! -e "$repo/plugins/core/commands/ship.md" ] && ! printf "%s" "$out" | grep -q "ship"'
ok "built-in list: has ship, steward, verify, feedback" '(for n in ship steward verify feedback; do grep -qxF "$n" "$repo/scripts/builtin-commands.txt" || exit 1; done)'
ok "this repo: every command names itself, so its bare /name works" '(for f in "$repo"/plugins/*/commands/*.md; do
  [ "$(sed -n "2p" "$f")" = "name: $(basename "$f" .md)" ] || exit 1; done)'
ok "built-in list: send-it and adopt are free" '! grep -qxE "send-it|adopt" "$repo/scripts/builtin-commands.txt"'

if [ "$fails" -gt 0 ]; then echo "check-names: $fails of $checks checks failed"; exit 1; fi
echo "check-names: $checks checks passed"
