#!/usr/bin/env bash
# SessionStart: stdout becomes context for the session. Orient Claude fast:
# mode, detected stacks, git state, current task, last handoff, recent learnings.
source "$(dirname "$0")/common.sh"

root="$(project_dir)"
mode="$(harness_mode)"
H="$root/.harness"
# Claude Code keeps 10,000 characters of a hook's output, so each section that reads a file the
# project grows has a byte cap as well as a line cap, cut at a whole line, with a note saying where
# the rest is. scripts/check-budget.sh measures the whole output with every section filled.
# first_of FILE|- LINES BYTES WHERE: lines from the top. last_of FILE LINES BYTES WHERE: from the end.
first_of() {
  LC_ALL=C awk -v n="$2" -v b="$3" -v f="$4" '
    NR > n || used + length($0) + 1 > b { more = 1; exit }
    { print; used += length($0) + 1 }
    END { if (more) print "(cut here to keep the session start short; the rest is in " f ")" }' "$1"
}
last_of() {
  tail -n "$2" "$1" | LC_ALL=C awk -v b="$3" -v f="$4" '{ l[NR] = $0 }
    END { s = NR + 1; used = 0
          for (i = NR; i >= 1; i--) { if (used + length(l[i]) + 1 > b) break; used += length(l[i]) + 1; s = i }
          if (s > 1) print "(older lines are in " f ")"
          for (i = s; i <= NR; i++) print l[i] }'
}
# Claude writes here too (current-task, handoff.md), so set the folder up before it does.
git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1 && harness_dir >/dev/null

echo "## Harness context"
echo "- Mode: **${mode}** (set by HARNESS_MODE or .harness/mode). interactive = light checks; parallel/auto = strict stop checks, progress log."
echo "- Harness scripts dir: ${CLAUDE_PLUGIN_ROOT:-unknown}/scripts (worktree.sh, rid-check.sh, prove.sh, one per command below)"
echo "- **Scope: change only what the task needs.** What was broken before goes in your report, unrepaired. New code that needs shared older code to act differently gets its own version. Reuse before you add a file."
echo "- **The request and its approved stories are decided.** What a finding, a doc or good practice asks against or beyond them is a question for the user: report it, don't build it."
echo "- **Contract first.** A change to an API call, server action, form or saved data: load the \`api-contracts\` skill before you write code."
# Fixed entry points to some of those scripts, rewritten each session: .harness/bin/evidence,
# .harness/bin/team-skills, .harness/bin/baselines, .harness/bin/mutation,
# .harness/bin/risk-tier, .harness/bin/rules, .harness/bin/new-failures and so on. A command file, a permission rule and a tool's
# shell (which has no
# CLAUDE_PROJECT_DIR) can then all name the same short path, whatever folder the plugin is in.
# Nothing is written through a link: a repository could ship .harness/bin, or a file in it, as a
# link to something of the user's, so a linked folder (.harness or .harness/bin) is left alone
# and a file is replaced.
proot="$(cd "$(dirname "$0")/../.." 2>/dev/null && pwd)"
if [ -d "$H" ] && [ ! -L "$H" ] && [ -n "$proot" ] && [ ! -L "$H/bin" ] && mkdir -p "$H/bin" 2>/dev/null; then
  for pair in "evidence:scripts/evidence.sh" "team-skills:skills/adopt/scripts/team-skills.sh" "baselines:scripts/baselines.sh" "mutation:scripts/mutation.sh" "risk-tier:scripts/risk-tier.sh" "rules:scripts/rules.sh" "impact:scripts/impact.sh" "pr-bot:scripts/pr-bot.sh" "tests-first:scripts/tests-first.sh" "qa:scripts/qa.sh" "poc:scripts/poc.sh" "new-failures:scripts/new-failures.sh" "tidy:scripts/tidy.sh" "fix-scope:scripts/fix-scope.sh"; do
    if [ -f "$proot/${pair#*:}" ]; then
      rm -f "$H/bin/${pair%%:*}" 2>/dev/null
      printf '#!/usr/bin/env bash\n# Written by the harness at session start, and rewritten each session. Do not edit.\nCLAUDE_PROJECT_DIR=%q exec %q "$@"\n' \
        "$root" "$proot/${pair#*:}" > "$H/bin/${pair%%:*}" 2>/dev/null && chmod +x "$H/bin/${pair%%:*}" 2>/dev/null
    fi
  done
  echo "- Commands, run as \`.harness/bin/<name>\`: \`new-failures -- <command>\` (which failures this change caused), \`tidy\` (**before a commit**: repeated, unused and over-complex code it added; clean it up), \`fix-scope <commit>\` (what fixes since then add beyond a fix), \`baselines\` (suppressions, dropped tests), \`evidence\`, \`risk-tier\`, \`mutation\`, \`impact\` (with Ariadne: tests a change reaches), \`rules\`, \`team-skills\`, \`tests-first\`, \`qa\`, \`poc\`, \`pr-bot\` (only when asked)"
fi

# Stack detection (shallow, skips heavy dirs)
stacks=""
found() { find "$root" -maxdepth 3 \( -name node_modules -o -name target -o -name .git -o -name vendor -o -name dist -o -name build \) -prune -o -name "$1" -print -quit 2>/dev/null; }
pj="$(found package.json)"
if [ -n "$pj" ]; then
  s="ts"
  grep -q '"next"' "$pj" 2>/dev/null && s="$s/next"
  grep -q '"expo"' "$pj" 2>/dev/null && s="$s/expo"
  grep -q '"react"' "$pj" 2>/dev/null && s="$s/react"
  stacks="$stacks $s"
fi
[ -n "$(found go.mod)" ] && stacks="$stacks go"
[ -n "$(found Cargo.toml)" ] && stacks="$stacks rust"
[ -n "$(found pyproject.toml)" ] && stacks="$stacks python"
echo "- Detected stacks:${stacks:- none}"
if ls "$root"/architecture/*.c4 >/dev/null 2>&1; then
  echo "- Architecture model: \`architecture/\` (LikeC4). Read it before cross-service work; update it in the same change when services, stores, or dependencies change (architecture skill)."
fi

if git -C "$root" rev-parse --git-dir >/dev/null 2>&1; then
  br="$(git -C "$root" branch --show-current 2>/dev/null)"
  dirty="$(git -C "$root" status --porcelain 2>/dev/null | wc -l | tr -d ' ')"
  echo "- Git: branch \`${br:-detached}\`, ${dirty} uncommitted file(s)"
fi

if [ -f "$H/ports.env" ]; then
  echo "- Worktree ports (use these, not defaults): $(grep -v '^#' "$H/ports.env" | tr '\n' ' ')"
fi

# Decision records, the team's rules: the folder .harness/records-source names, or the copy that
# /records syncs into .harness/records/ when it names a URL, or else docs/adr/. Listed before the
# task and handoff so they can't be pushed past the context cap. Reads the synced copy's format,
# our Status: line, adr-tools' "## Status" heading, and MADR front matter; no status = accepted.
src=""; [ -f "$H/records-source" ] && src="$(head -n 1 "$H/records-source" | tr -d '\r')"
case "$src" in
  *://*) rdir=".harness/records" ;;
  "") rdir="docs/adr" ;;
  *) rdir="${src%/}" ;;
esac
note=""
case "$src" in *://*)
  if [ ! -f "$root/$rdir/index.md" ]; then note="not synced yet: run /records"
  elif [ -n "$(find "$root/$rdir/index.md" -mtime +7 2>/dev/null)" ]; then note="last synced more than a week ago: run /records"
  fi ;;
esac
set --
for f in "$root/$rdir"/*.md; do
  case "$(basename "$f")" in index.md|INDEX.md|README.md|readme.md|[Tt]emplate*) continue ;; esac
  [ -f "$f" ] && set -- "$@" "$f"
done
[ -n "$note" ] && note="The team keeps its decision records at $src; $note."
if [ $# -eq 0 ] && [ -n "$note" ]; then
  printf '\n## Decision records\n- %s\n' "$note"
elif [ $# -gt 0 ]; then
  LC_ALL=C awk -v max=40 -v b=1750 -v lmax=160 -v dir="$rdir" -v note="$note" '
    function cut(s, m) { if (length(s) <= m) return s; s = substr(s, 1, m - 3); sub(/[\300-\377][\200-\277]*$/, "", s); return s "..." }
    function done_file(  s) {
      if (f == "" || (st != "" && st != "accepted" && st != "proposed")) return
      if (title == "") { title = f; sub(/\.md$/, "", title); gsub(/-/, " ", title) }
      s = "- " title; if (st == "proposed") { s = s " (proposed)"; kp++ } else ka++
      if (tg != "") s = s " [" tg "]"
      if (ap != "") s = s " (applies to: " ap ")"
      line[++k] = cut(s, lmax)
    }
    FNR == 1 { done_file(); f = FILENAME; sub(/.*\//, "", f); title = st = ap = tg = ""; next_st = 0 }
    { sub(/\r$/, ""); l = tolower($0) }
    next_st && $0 ~ /[^ \t]/ { st = l; sub(/^[^a-z]*/, "", st); sub(/[^a-z].*/, "", st); next_st = 0; next }
    title == "" && /^# / { title = $0; sub(/^#[ \t]*/, "", title) }
    st == "" && l ~ /^#+[ \t]*status[ \t]*$/ { next_st = 1; next }
    st == "" && l ~ /^[-*_ \t]*status[*_]*:/ { st = l; sub(/^[-*_ \t]*status[*_]*:/, "", st); sub(/^[^a-z]*/, "", st); sub(/[^a-z].*/, "", st) }
    tg == "" && l ~ /^tags:/ { tg = $0; sub(/^[Tt]ags:[ \t]*/, "", tg) }
    ap == "" && l ~ /^[-*_ \t]*applies to[*_]*:/ { ap = $0; sub(/^[-*_ \t]*[Aa]pplies to[*_]*:[*_]*[ \t]*/, "", ap) }
    END {
      done_file(); if (!k && note == "") exit
      print ""; print "## Decision records (" dir "/: " ka + 0 " accepted, " kp + 0 " proposed)"
      if (note != "") print "- " note
      if (!k) exit
      print "The team'"'"'s rules. Follow the accepted ones, and the proposed ones unless told otherwise; read a record in full before changing code it covers. The reviewer checks every change against them. Never edit them: a change of direction is a new record."
      for (i = 1; i <= k && i <= max && used + length(line[i]) + 1 <= b; i++) { print line[i]; used += length(line[i]) + 1 }
      if (i <= k) print "- and " (k - i + 1) " more in " dir "/"
    }' "$@"
fi

# The supply-chain lock (.harness/supply-lock.json, written by /icm audit once the user has looked
# at what the project's plugins, skills, MCP servers and settings hooks can run): say so when
# something it pinned has changed, appeared or gone. Files only, a fraction of a second.
sl="$(dirname "$0")/../../skills/icm/scripts/supply-lock.sh"
if [ -s "$H/supply-lock.json" ] && [ -f "$sl" ]; then
  if git -C "$root" ls-files --error-unmatch -- .harness/supply-lock.json >/dev/null 2>&1; then
    echo "- This repo commits a supply-chain lock (.harness/supply-lock.json). A lock counts only when it was written on this machine, so it is ignored. /icm audit shows what would run here."
  else
    drift="$(bash "$sl" --project "$root" check --brief 2>/dev/null)"
    if [ -n "$drift" ]; then
      echo
      echo "## Supply chain: not what was locked"
      echo "Something sessions here can run has changed since the user last looked. Say so before relying on it. \`/icm audit\` shows what it runs now and locks it again."
      printf '%s\n' "$drift" | first_of - 20 600 "/icm audit"
    fi
  fi
fi

# Team skills adopted with /adopt (.harness/team-skills.json): what loads at which step, and any
# whose files changed since the user approved them, which are not trusted until re-approved.
ts="$(dirname "$0")/../../skills/adopt/scripts/team-skills.sh"
# The ledger of skill loads only matters for the session it was written in; keep its tail.
if [ -f "$H/skill-loads.log" ] && [ "$(wc -l < "$H/skill-loads.log" | tr -d ' ')" -gt 4000 ]; then
  tail -n 1000 "$H/skill-loads.log" > "$H/skill-loads.log.tmp" 2>/dev/null && mv -f "$H/skill-loads.log.tmp" "$H/skill-loads.log"
fi
if [ -s "$H/team-skills.json" ] && git -C "$root" ls-files --error-unmatch -- .harness/team-skills.json >/dev/null 2>&1; then
  echo "- This repo commits a team-skills map (.harness/team-skills.json). A map counts only when you approved it on this machine, so it is ignored. /adopt lets you review those skills yourself."
elif [ -s "$H/team-skills.json" ] && [ -f "$ts" ]; then
  tlist="$(bash "$ts" --project "$root" list 2>/dev/null)"
  if [ -n "$tlist" ]; then
    echo
    echo "## Team skills (adopted with /adopt: $(printf '%s\n' "$tlist" | grep -c .))"
    echo "The team's own skills, mapped to senna's steps. Load a build skill before you write code it covers; senna's steps load the others. On a convention the team's wins; senna's guards, review gate and asking before outward actions stay on."
    printf '%s\n' "$tlist" | while IFS="$(printf '\t')" read -r st step name invoke path approved paths; do
      for_paths=""; [ "$paths" != - ] && for_paths=" (for: $paths)"
      case "$st" in
        ok) if [ "$invoke" != - ]; then echo "- $name → $step$for_paths: Skill \"$invoke\""
            else echo "- $name → $step$for_paths: read $path/SKILL.md"; fi ;;
        changed) echo "- $name → $step: CHANGED since it was approved on $approved. Do not follow it; tell the user to run /adopt to read and re-approve it." ;;
        *) echo "- $name → $step: missing at $path. Tell the user to run /adopt." ;;
      esac
    done | first_of - 30 800 "the full list: .harness/bin/team-skills list"
  fi
elif [ ! -e "$H/team-skills.json" ]; then
  n_own=0
  for f in "$root"/.claude/skills/*/SKILL.md "$root"/.agents/skills/*/SKILL.md; do [ -f "$f" ] && n_own=$((n_own + 1)); done
  [ "$n_own" -gt 0 ] && echo "- This repo has $n_own skill(s) of its own (.claude/skills, .agents/skills) that senna's steps don't know about. /adopt maps them, with your approval for each (or records that none is wanted, which ends this note)."
fi

if [ -f "$H/current-task" ]; then
  t="$(head -n1 "$H/current-task")"
  if [ -f "$root/$t" ]; then
    echo
    echo "## Current task: $t"
    first_of "$root/$t" 50 1100 "$t"
    if td="$(tests_dir)" && [ "$(tests_state "$td")" = locked ]; then
      echo "- **Its tests were written first and are locked** (list: \`${td#"$root"/}/report.md\`). Build until they pass and never edit them; if one is wrong, stop and tell the user why. At the end: \`.harness/bin/tests-first verify\`, which also runs hidden ones."
    fi
  fi
fi

# Most recent handoff (manual beats auto if newer)
latest=""
for f in "$H/handoff.md" "$H/handoff-auto.md"; do
  [ -f "$f" ] || continue
  if [ -z "$latest" ] || [ "$f" -nt "$latest" ]; then latest="$f"; fi
done
if [ -n "$latest" ]; then
  echo
  echo "## Last handoff ($(basename "$latest"))"
  first_of "$latest" 60 1250 ".harness/$(basename "$latest")"
fi

# Where this session starts from. The baselines gate asks a session about what it did, so
# baselines.sh records how the work tree stands now, uncommitted work included
# (.harness/.baselines-start.json), and .harness/.session-start keeps the time (risk-tier.sh
# reads an untracked check written after it as part of the change). Neither is moved by a
# compaction, which can come in the middle of a turn. Nor while the gate still owes an ask: when
# something was done here since the gate last finished looking (.harness/.acted, left by
# progress-log.sh: the retry budget let a set go, or a turn ended without a stop), and the work
# tree is worse than the last record in a way the gate has not asked about, the record stays,
# so the next stop asks. Otherwise the session starts from where things stand: what the user
# did by hand between sessions is not the session's.
if git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1 && [ "$(jget '.source')" != compact ]; then
  bl="$(dirname "$0")/../../scripts/baselines.sh"
  moved=1
  if [ "${HARNESS_BASELINES:-on}" != off ] && [ -f "$bl" ] && harness_dir >/dev/null; then
    if [ -f "$H/.acted" ] && [ ! -L "$H/.acted" ] && [ -f "$H/.baselines-start.json" ] && [ ! -L "$H/.baselines-start.json" ]; then
      owed="$(bash "$bl" --project "$root" check --session 2>/dev/null)"; rc=$?
      if [ "$rc" -eq 1 ] && [ -n "$owed" ] \
        && ! gate_seen "$(baselines_gate_key)" "$(printf '%s\n' "$owed" | git hash-object --stdin 2>/dev/null)"; then moved=0; fi
    fi
    [ "$moved" -eq 0 ] || bash "$bl" --project "$root" mark >/dev/null 2>&1
  fi
  if [ "$moved" -eq 1 ] || [ ! -f "$H/.session-start" ]; then
    harness_dir >/dev/null && hwrite "$H/.session-start" "$(date +%s)"
  fi
fi

# The rules' model check (.harness/rules/, kept by /retro): when the model the project's sessions
# run is not the one its rules were last replayed on, say so once. The hook is not told the
# model, so it is read from the newest transcript of this project that has an answer in it,
# which makes the notice one session late. Local files only.
rs="$(dirname "$0")/../../scripts/rules.sh"
if [ -d "$H/rules" ] && [ -f "$rs" ]; then
  tp="$(jget '.transcript_path')"; model=""
  if [ -n "$tp" ] && [ -d "$(dirname "$tp")" ]; then
    while IFS= read -r t; do
      [ -f "$t" ] || continue
      model="$(tail -n 200 "$t" 2>/dev/null | jq -Rr 'fromjson? | select(.type == "assistant") | .message.model // empty' 2>/dev/null | grep -v '^<' | tail -n 1)"
      [ -n "$model" ] && break
    done <<TRANSCRIPTS
$(ls -t "$(dirname "$tp")"/*.jsonl 2>/dev/null | head -n 4)
TRANSCRIPTS
  fi
  if [ -n "$model" ]; then
    due="$(bash "$rs" --project "$root" due "$model" 2>/dev/null)"
    if [ -n "$due" ]; then
      echo
      echo "## Rules: the model changed"
      printf '%s\n' "$due"
    fi
  fi
fi

if [ -f "$H/learnings.md" ]; then
  echo
  echo "## Project learnings (most recent)"
  last_of "$H/learnings.md" 25 600 .harness/learnings.md
fi
G="${HOME}/.claude/harness/learnings.md"
if [ -f "$G" ]; then
  echo
  echo "## Global learnings (most recent)"
  # shellcheck disable=SC2088  # the note names the path as the user would type it
  last_of "$G" 15 300 "~/.claude/harness/learnings.md"
fi
exit 0
