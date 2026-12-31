#!/usr/bin/env bash
# Fixture test for scripts/check-budget.sh (gap 12): a plugins tree at each limit passes, and one
# byte or character over each limit fails with a line naming the file. The real tree passes too.
# Run by scripts/validate.sh. Exit 0 = all pass, 1 = a check failed.
# shellcheck disable=SC2034  # variables set here are read inside the eval'd checks
set -uo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
cb="$here/scripts/check-budget.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/check-budget-test.XXXXXX")" || exit 1
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
fails=0; checks=0
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1 (output: $(printf '%s' "$out" | head -c 600 | tr '\n' ' '))"; fails=$((fails + 1)); }; }

# rep N CHAR: CHAR N times.
rep() { awk -v n="$1" -v c="$2" 'BEGIN { s = ""; for (i = 0; i < n; i++) s = s c; printf "%s", s }'; }
# tree DIR SKILL_BYTES DESC_CHARS FOLDED_CHARS START_BYTES TYPED(yes|no)
tree() {
  local d="$1"; mkdir -p "$d/plugins/x/skills/big" "$d/plugins/x/skills/long" "$d/plugins/x/commands" "$d/plugins/x/hooks/scripts" "$d/scripts"
  { printf -- '---\nname: big\ndescription: d\n---\n'; } > "$d/plugins/x/skills/big/SKILL.md"
  local have; have="$(wc -c < "$d/plugins/x/skills/big/SKILL.md" | tr -d ' ')"
  rep $(($2 - have)) a >> "$d/plugins/x/skills/big/SKILL.md"
  # Two-byte characters count once: 10 of them plus the rest in ASCII.
  printf -- '---\nname: long\ndescription: %s%s\n---\nbody\n' "$(rep 10 'é')" "$(rep $(($3 - 10)) b)" > "$d/plugins/x/skills/long/SKILL.md"
  printf -- '---\nname: folded\ndescription: >\n  %s\n  %s\nargument-hint: x\n---\nbody\n' "$(rep 500 c)" "$(rep $(($4 - 501)) c)" > "$d/plugins/x/commands/folded.md"
  printf -- '---\nname: orch\ndescription: runs things\n' > "$d/plugins/x/commands/orch.md"
  [ "$6" = yes ] && echo 'disable-model-invocation: true' >> "$d/plugins/x/commands/orch.md"
  printf -- '---\nbody\n' >> "$d/plugins/x/commands/orch.md"
  printf '# list\nx/commands/orch\n' > "$d/scripts/typed-only-commands.txt"
  printf '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"\\"${CLAUDE_PLUGIN_ROOT}/hooks/scripts/start.sh\\""}]}]}}\n' > "$d/plugins/x/hooks/hooks.json"
  printf '#!/usr/bin/env bash\nhead -c %d /dev/zero | tr "\\\\0" z\n' "$5" > "$d/plugins/x/hooks/scripts/start.sh"
}

tree "$tmp/at" 20000 1024 1024 9500 yes
out="$(bash "$cb" "$tmp/at" 2>&1)"; code=$?
ok "every size at its limit: passes" '[ "$code" -eq 0 ] && [ -z "$out" ]'

tree "$tmp/over" 20001 1025 1025 9501 no
out="$(bash "$cb" "$tmp/over" 2>&1)"; code=$?
ok "over: fails" '[ "$code" -eq 1 ]'
ok "over: a skill one byte over is named" 'printf "%s" "$out" | grep -F "plugins/x/skills/big/SKILL.md is 20001 bytes" >/dev/null'
ok "over: a description one character over is named, two-byte characters counted once" 'printf "%s" "$out" | grep -F "plugins/x/skills/long/SKILL.md has a 1025-character description" >/dev/null'
ok "over: a folded description is joined and counted" 'printf "%s" "$out" | grep -F "plugins/x/commands/folded.md has a 1025-character description" >/dev/null'
ok "over: SessionStart one byte over is named" 'printf "%s" "$out" | grep -F "start.sh prints 9501 bytes" >/dev/null'
ok "over: a typed-only command without the key is named" 'printf "%s" "$out" | grep -F "plugins/x/commands/orch.md is orchestration" >/dev/null'

# Where the checkout is must not decide it: the same tree in a folder with a longer name measures the
# same, with the plugin's own folder counted at a fixed length (CI's path is longer than most).
for d in "$tmp/s" "$tmp/a-much-longer-folder-name-than-the-other-one"; do
  tree "$d" 100 20 600 1 yes
  # shellcheck disable=SC2016  # the variable belongs to the hook
  printf '#!/usr/bin/env bash\nfor i in 1 2 3; do echo "$CLAUDE_PLUGIN_ROOT/scripts and more"; done\n' > "$d/plugins/x/hooks/scripts/start.sh"
done
out="$(for d in "$tmp/s" "$tmp/a-much-longer-folder-name-than-the-other-one"; do bash "$cb" "$d" -v 2>&1 | sed -n 's/^start \([0-9]*\) .*/\1/p'; done | tr '\n' ' ')"
ok "a longer path to the checkout measures the same: 3 lines of 70 + 18 characters" '[ "$out" = "264 264 " ]'

# Descriptions in the other shapes YAML allows are read whole: a plain value continued on
# indented lines, and a folded block with a blank line in it.
mkdir -p "$tmp/shapes/plugins/y/agents"
printf -- '---\nname: plain\ndescription: %s\n  %s\ntools: Read\n---\nbody\n' "$(rep 600 d)" "$(rep 600 d)" > "$tmp/shapes/plugins/y/agents/plain.md"
printf -- '---\nname: blank\ndescription: >\n  %s\n\n  %s\n---\nbody\n' "$(rep 600 e)" "$(rep 600 e)" > "$tmp/shapes/plugins/y/agents/blank.md"
out="$(bash "$cb" "$tmp/shapes" 2>&1)"; code=$?
ok "a plain description on two lines is measured whole" 'printf "%s" "$out" | grep -F "plugins/y/agents/plain.md has a 1201-character description" >/dev/null'
ok "a folded description with a blank line is measured whole" 'printf "%s" "$out" | grep -F "plugins/y/agents/blank.md has a 1201-character description" >/dev/null'

printf 'x/commands/gone\n' >> "$tmp/at/scripts/typed-only-commands.txt"
out="$(bash "$cb" "$tmp/at" 2>&1)"; code=$?
ok "a typed-only entry with no file fails" '[ "$code" -eq 1 ] && printf "%s" "$out" | grep -F "plugins/x/commands/gone.md does not exist" >/dev/null'

out="$(bash "$cb" "$here" -v 2>&1)"; code=$?
ok "the real tree is within budget" '[ "$code" -eq 0 ]'
out="$(printf '%s\n' "$out" | sed -n 's|^start \([0-9]*\) plugins/core/.*|\1|p')"
ok "with 100 bytes to spare at core's session start, for what a machine adds of its own" '[ -n "$out" ] && [ "$out" -le 9400 ]'

if [ "$fails" -gt 0 ]; then echo "check-budget: $fails of $checks check(s) failed"; exit 1; fi
echo "check-budget: $checks checks passed"
