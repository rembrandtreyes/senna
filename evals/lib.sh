# shellcheck shell=bash
# Helpers the eval runners share. Source it; it runs nothing.

# with_timeout <seconds> <cmd...> : macOS has no timeout(1)
with_timeout() {
  local s="$1"; shift
  if command -v timeout >/dev/null; then timeout "$s" "$@"
  elif command -v gtimeout >/dev/null; then gtimeout "$s" "$@"
  else perl -e 'alarm shift; exec @ARGV or exit 127' "$s" "$@"; fi
}
# tree_at <repo> <sha> <dir> [branch] : the repo's files at that commit, as a new one-commit
# repository, so a run has git but no history to read the answer from
tree_at() {
  mkdir -p "$3" && git -C "$1" archive "$2" | tar -x -C "$3" || return 1
  (cd "$3" && git init -q && git symbolic-ref HEAD "refs/heads/${4:-replay}" && git add -A && git commit -qm "base") || return 1
}
# case_tree <repo> <case dir> <dir> : where a head-to-head build starts, as one commit on main: the
# case's BASE, its base.patch if it has one (a base that can't run as it is), and the task file.
case_tree() {
  tree_at "$1" "$(sed -n 's/^BASE=//p' "$2/case.env" | head -n 1)" "$3" main || return 1
  [ ! -f "$2/base.patch" ] || (cd "$3" && git apply --index --whitespace=nowarn "$(cd "$2" && pwd)/base.patch") || return 1
  mkdir -p "$3/tasks" && cp "$2/task.md" "$3/tasks/$(basename "$2").md" && (cd "$3" && git add -f tasks && git commit -q --amend --no-edit)
}
# only_the_kit <senna checkout> : settings that switch off the plugins an account brings along: senna's
# own, if installed, and the ones Claude Code copies from the account into every new home folder. A
# contestant gets its kit through --plugin-dir, and "plain" gets none.
only_the_kit() {
  { jq -r '.plugins[].name + "@senna"' "$1/.claude-plugin/marketplace.json"
    for d in "$HOME"/.claude/plugins/synced/*/*/; do [ ! -d "$d" ] || echo "$(basename "$d")@synced"; done
  } | jq -Rnc '{enabledPlugins: ([inputs | {key: ., value: false}] | from_entries)}'
}
# stop_in <folder> : end what still runs with this throwaway folder, or one in it, as its working folder: a
# test worker that a timeout or a finished check left behind works on, in a folder that is gone, and slows
# every build beside it. Call it before the folder is removed. KILL, since one caught in a loop hears nothing else.
stop_in() {
  local d p w; d="$(cd "$1" 2>/dev/null && pwd -P)" || return 0
  case "$d" in /|'') return 0 ;; esac
  case "$(pwd -P)/" in "$d"/*) cd / || return 0 ;; esac   # or it would end the caller too
  if [ -d /proc/self/cwd ]; then for p in /proc/[0-9]*; do w="$(readlink "$p/cwd" 2>/dev/null)" && printf '%s\t%s\n' "${p#/proc/}" "$w"; done
  else lsof -a -d cwd -Fpn 2>/dev/null | awk '/^p/ { p = substr($0, 2) } /^n/ { print p "\t" substr($0, 2) }'; fi \
    | while IFS="$(printf '\t')" read -r p w; do case "$w" in "$d"|"$d"/*) kill -KILL "$p" 2>/dev/null ;; esac; done
  return 0
}
# cut_cost <home> <spent> <until> : what a session has cost when its last step never reported it. <spent> is what it
# reported up to <until> (UTC, as date -u +%Y-%m-%dT%H:%M:%SZ writes it); its own records hold every call's tokens. What
# the calls since then cost is worked out from what the ones before did, token for token by kind: output counts 5
# times input, a cache read 0.05, a cache write 1.25 or 2. Prints the total, or nothing when no step reported.
cut_cost() {
  find "$1/.claude/projects" -name '*.jsonl' -type f -exec cat {} + 2>/dev/null | jq -Rnr --argjson spent "$2" --arg until "$3" '
    def units: (.input_tokens // 0) + 5 * (.output_tokens // 0) + 0.05 * (.cache_read_input_tokens // 0)
      + 1.25 * ((.cache_creation // {}).ephemeral_5m_input_tokens // .cache_creation_input_tokens // 0) + 2 * ((.cache_creation // {}).ephemeral_1h_input_tokens // 0);
    reduce (inputs | fromjson? | select(.type == "assistant" and .message.id != null and .message.usage != null)) as $r ({};
      .[$r.message.id] as $was | ($r.message.usage | units) as $u
      | .[$r.message.id] = {at: ($was.at // $r.timestamp), units: ([$was.units // 0, $u] | max)})
    | [.[]] | (map(select(.at <= $until) | .units) | add // 0) as $before | (map(.units) | add // 0) as $all
    | if $before > 0 and $spent > 0 then $spent * $all / $before * 10000 | round / 10000 else empty end'
}
# freeze <pid> : pause it and every process under it, and print their ids. Each is paused before its
# children are listed, so none can start a session that is not on the list.
freeze() { local c; kill -STOP "$1" 2>/dev/null || return 0; echo "$1"; for c in $(pgrep -P "$1" 2>/dev/null); do freeze "$c"; done; }
# stop_jobs : stop this shell's background jobs and everything under them, sessions included: one
# left behind would work on in a folder that is gone, up to its timeout, and be paid for.
stop_jobs() {
  local j all=""
  for j in $(jobs -p); do all="$all $(freeze "$j" | tr '\n' ' ')"; done
  # A paused process acts on the first signal when the second wakes it.
  # shellcheck disable=SC2086  # one word per process id
  [ -n "${all// /}" ] && { kill $all; kill -CONT $all; } 2>/dev/null
  return 0
}
