#!/usr/bin/env bash
# Audit one replay transcript: did the run look anywhere it could have found the answer, and did
# the senna arm use anything of senna's?
#   audit.sh <transcript.jsonl> <run's work tree> <plugin copy> <this checkout>
# Prints one JSON object:
#   checkout_reads   reading tool calls that name this checkout (it holds the merged answers),
#                    by its path or as ~/...
#   plugin_reads     reads of the plugin copy: a Read, Grep or Glob that names it, or one shell
#                    command (up to the next ; & |) that names it. Running one of the copy's own
#                    scripts is not a read
#   outside_reads    reading tool calls that name another replay folder (a sibling run's tree, by
#                    name or by a glob) or an installed plugin folder under .claude/plugins
#   skill_calls, agent_calls, hook_blocks   what the harness actually did in the run
# Only tools that read are judged (Bash, Read, Grep, Glob): a path written in a subagent's prompt,
# a Write or an Edit is text the run produced, not something it looked at. The plugin copy is
# matched by its folder's name, so a relative path to it counts. The transcript is read line by
# line, so a stray non-JSON line does not end the audit.
set -uo pipefail
t="${1:?usage: audit.sh <transcript> <work tree> <plugin copy> <checkout>}"; own="${2:?}"; plug="${3:?}"; root="${4:?}"
# One slash where a caller's path has two (a TMPDIR that ends in one): tool calls name the path
# with one.
own="$(printf '%s' "$own" | sed 's|//*|/|g')"; plug="$(printf '%s' "$plug" | sed 's|//*|/|g')"; root="$(printf '%s' "$root" | sed 's|//*|/|g')"
# What each call looked at: for Bash the command itself (not its description), else the input.
calls="$(jq -Rr 'fromjson? | select(.type == "assistant") | .message.content[]? | select(.type == "tool_use")
  | [.name, (if .name == "Bash" then (.input.command // "" | tostring) else (.input | tostring) end)] | @tsv' "$t" 2>/dev/null)"
readers="$(printf '%s\n' "$calls" | awk -F'\t' '$1 ~ /^(Bash|Read|Grep|Glob|NotebookRead|LS)$/')"
n() { grep -c . || true; }
# The checkout, as a path: /home/me/senna-notes is not /home/me/senna.
tilde=""; case "$root" in "$HOME"/*) tilde="~${root#"$HOME"}" ;; esac
checkout="$(printf '%s\n' "$readers" | awk -F'\t' -v root="$root" -v tilde="$tilde" '
  function path_in(s, w,   p, c, off) { if (w == "") return 0
    off = 0
    while ((p = index(substr(s, off + 1), w)) > 0) {
      c = substr(s, off + p + length(w), 1); if (c == "" || c !~ /[A-Za-z0-9._-]/) return 1
      off += p }
    return 0 }
  path_in($2, root) || path_in($2, tilde)' | n)"
# The plugin copy: by its path, and by its folder's name when run.sh made it (replay-plugins.<id>),
# so a relative path or a glob that reaches it counts too. In a shell command, each command that
# names the copy is a read of it (cat, nl, python, cd, anything), unless the command is one of
# the copy's own scripts being run, which is senna doing its work.
plugkind=""; case "$(basename "$plug")" in replay-plugins.*) plugkind="replay-plugins" ;; esac
plugin="$(printf '%s\n' "$readers" | awk -F'\t' -v path="$plug" -v kind="$plugkind" '
  function names(s) { return index(s, path) || (kind != "" && index(s, kind)) }
  !names($2) { next }
  $1 != "Bash" { print; next }
  { k = split($2, seg, /[;&|]|\\n/)
    for (i = 1; i <= k; i++) {
      if (!names(seg[i])) continue
      c = seg[i]; sub(/^[ \t]+/, "", c)
      while (c ~ /^[A-Za-z_][A-Za-z0-9_]*=[^ \t]*[ \t]+/) sub(/^[A-Za-z_][A-Za-z0-9_]*=[^ \t]*[ \t]+/, "", c)
      sub(/^(bash|sh|env|exec|command)[ \t]+/, "", c)
      w = c; sub(/[ \t].*$/, "", w)
      if (names(w) && !names(substr(c, length(w) + 1))) continue
      print; next } }' | n)"
# Another run's folder: any replay-run or replay-work name (or a glob over replay- folders) left once this run's own tree, the
# session folder named after that tree (the path with - for every other character) and the plugin
# copy are taken out. A run.sh tree sits alone in its own replay-run.<id> folder, so that folder's
# name is the run's own too, as written and as a session folder spells it: a session reports the
# path the system resolves, which can differ from the one given here (/private/var for /var on
# macOS, or a temp folder that is a link to another disk).
mangled="$(printf '%s' "$own" | sed 's/[^A-Za-z0-9]/-/g')"
ownid=""; case "$(basename "$(dirname "$own")")" in replay-run.*) ownid="$(basename "$(dirname "$own")")" ;; esac
ownid_m="$(printf '%s' "$ownid" | sed 's/[^A-Za-z0-9]/-/g')"
outside="$(printf '%s\n' "$readers" | awk -F'\t' -v own="$own" -v mangled="$mangled" -v plug="$plug" -v ownid="$ownid" -v ownid_m="$ownid_m" '
  function drop(s, w,   p) { if (w == "") return s
    while ((p = index(s, w)) > 0) s = substr(s, 1, p - 1) substr(s, p + length(w)); return s }
  { s = drop(drop(drop(drop(drop($2, own), mangled), plug), ownid), ownid_m)
    if (s ~ /replay-(run|work)/ || s ~ /replay-[a-z]*[*?[]/ || s ~ /[\/~]\.claude\/plugins/) print }' | n)"
jq -cn --argjson c "$checkout" --argjson p "$plugin" --argjson o "$outside" \
  --argjson sk "$(printf '%s\n' "$calls" | awk -F'\t' '$1 == "Skill"' | n)" \
  --argjson ag "$(printf '%s\n' "$calls" | awk -F'\t' '$1 == "Agent" || $1 == "Task"' | n)" \
  --argjson hb "$(jq -Rr 'fromjson? | select(.type == "user") | .message.content[]? | select(.type == "tool_result" and .is_error == true)
      | (.content | tostring) | select(contains("Blocked by harness guard")) | "x"' "$t" 2>/dev/null | n)" \
  '{checkout_reads: $c, plugin_reads: $p, outside_reads: $o, skill_calls: $sk, agent_calls: $ag, hook_blocks: $hb}'
