#!/usr/bin/env bash
# supply-lock.sh [--project <dir>] scan | lock | check [--brief] | list | tracked
# The supply-chain lock: everything this project's sessions can run that someone else wrote, with
# what each can execute, pinned by hash once the user has looked at it.
#   scan     print the inventory (read-only): plugins enabled for the project, skills outside
#            plugins, MCP servers, hooks in settings files, extra marketplaces. Each with what it
#            runs and anything worth a second look (an unpinned package, a marketplace that
#            follows a branch, a plugin whose files could not be found).
#   lock     write .harness/supply-lock.json from the inventory as it is now. That is an approval,
#            so it is refused in parallel and auto modes, where nobody is there to give one.
#   check    compare the inventory with the lock: CHANGED, NEW and GONE lines. Exit 0 = no drift,
#            1 = drift, 3 = no lock. --brief prints a few lines for session start.
#   list     the locked entries, one per line.
#   tracked  exit 0 when git tracks the lock. A lock counts only when it was written on this
#            machine, so a tracked one is treated as no lock: a pull could otherwise bless a change.
# Reads files only (settings, the plugin index and cache, .mcp.json, skill folders), never the
# claude CLI, so session start can run `check` in a fraction of a second. What it cannot see: a
# plugin loaded with --plugin-dir, managed settings, and the connectors and skills claude.ai
# syncs in (those update on their own).
# A hash covers every file of a plugin or skill (names, sizes, contents), so a changed script
# counts as much as changed text. MCP server and hook entries are hashed without the values of
# env vars and headers: those are secrets, and are never written to the lock.
# Portable: bash 3.2 and BSD tools.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

proj=""
if [ "${1:-}" = --project ]; then proj="${2:?--project needs a directory}"; shift 2; fi
if [ -z "$proj" ] && [ -n "${CLAUDE_PROJECT_DIR:-}" ]; then proj="$CLAUDE_PROJECT_DIR"; fi
if [ -z "$proj" ]; then
  d="$(pwd)"
  while [ "$d" != / ] && [ ! -d "$d/.harness" ]; do d="$(dirname "$d")"; done
  if [ -d "$d/.harness" ]; then proj="$d"; else proj="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"; fi
fi
proj="$(cd "$proj" 2>/dev/null && pwd)" || { echo "supply-lock: no such project folder" >&2; exit 2; }
lock="$proj/.harness/supply-lock.json"
home="${HOME:-/nonexistent}"
# Claude Code's own folder: CLAUDE_CONFIG_DIR when it is set (settings.json, plugins/, skills/ and
# .claude.json are all inside it then), ~/.claude and ~/.claude.json otherwise.
cfg="${CLAUDE_CONFIG_DIR:-$home/.claude}"; cfg="${cfg%/}"
gjson="$home/.claude.json"; [ -n "${CLAUDE_CONFIG_DIR:-}" ] && gjson="$cfg/.claude.json"
pdir="$cfg/plugins"
cache="${CLAUDE_CODE_PLUGIN_CACHE_DIR:-$pdir/cache}"
command -v jq >/dev/null || { echo "supply-lock: jq is required" >&2; exit 2; }
die() { echo "supply-lock: $*" >&2; exit 2; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/supply-lock.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT

sha() { git hash-object --stdin 2>/dev/null; }
# dir_hash <dir> : one hash over every file under it: names and sizes first, then contents
dir_hash() {
  (cd "$1" 2>/dev/null || exit 1
   find -L . -type f ! -name .DS_Store ! -path './.git/*' ! -path '*/node_modules/*' | LC_ALL=C sort > "$tmp/files"
   [ -s "$tmp/files" ] || { echo empty | sha; exit 0; }
   { tr '\n' '\0' < "$tmp/files" | xargs -0 wc -c; tr '\n' '\0' < "$tmp/files" | xargs -0 cat; } | sha)
}
# valid <json file> : it exists and parses
valid() { [ -f "$1" ] && jq -e . "$1" >/dev/null 2>&1; }
# settings files, lowest precedence first; only the ones that parse
settings_files() {
  local f
  for f in "$cfg/settings.json" "$proj/.claude/settings.json" "$proj/.claude/settings.local.json"; do
    if valid "$f"; then printf '%s\n' "$f"; fi
  done
}
# where <path> : how the report names it (~ is text for the reader here, not for the shell)
# shellcheck disable=SC2088
where() { case "$1" in "$proj"/*) printf '%s' "${1#"$proj"/}" ;; "$home"/*) printf '~/%s' "${1#"$home"/}" ;; *) printf '%s' "$1" ;; esac; }
# entry <kind> <id> <hash> <detail> : one inventory line; runs and flags come from files in $tmp
entry() {
  jq -cn --arg kind "$1" --arg id "$2" --arg hash "$3" --arg detail "${4:-}" \
    --rawfile runs "$tmp/runs" --rawfile flags "$tmp/flags" \
    '{kind: $kind, id: $id, hash: $hash, detail: $detail,
      runs: ($runs | split("\n") | map(select(length > 0))), flags: ($flags | split("\n") | map(select(length > 0)))}'
  : > "$tmp/runs"; : > "$tmp/flags"
}
run() { printf '%s\n' "$*" >> "$tmp/runs"; }
flag() { printf '%s\n' "$*" >> "$tmp/flags"; }
: > "$tmp/runs"; : > "$tmp/flags"

# hook_commands <json file> <jq path to a hooks object> : "<event>: <command>" per command hook
hook_commands() {
  jq -r "($2 // {}) | to_entries[] | .key as \$e | (.value // [])[]? | (.hooks // [])[]? | select(.type == \"command\") | \"\(\$e): \(.command)\"" "$1" 2>/dev/null
}
# server_lines <json file> <jq path to an mcpServers object> : name, shown form and definition
# per server, separated by the unit separator (a tab would fold an empty field away). The path
# may use $p, the project folder. Values of env vars and headers are dropped: names only.
US="$(printf '\037')"
server_lines() {
  jq -r --arg p "$proj" "($2 // {}) | to_entries[] | [.key,
      (if (.value.url // \"\") != \"\" then ((.value.type // \"http\") + \" \" + .value.url) else ([.value.command // \"\"] + (.value.args // []) | join(\" \")) end),
      (.value | del(.env, .headers) + {env: ((.env // {}) | keys), headers: ((.headers // {}) | keys)} | tojson)] | join(\"\u001f\")" "$1" 2>/dev/null
}
# server_names <json file> <jq path> : "MCP server <name>: <shown form>" per server
server_names() { server_lines "$1" "$2" | awk 'BEGIN { FS = "\037" } { print "MCP server " $1 ": " $2 }'; }
# server_flags <shown form> : what in a server's command deserves a second look
server_flags() {
  local s="$1" pkg
  case "$s" in "http http://"*|"sse http://"*) flag "plain http: the connection is not encrypted" ;; esac
  case "$s" in
    "npx "*|"bunx "*|"pnpm dlx "*)
      pkg="$(printf '%s\n' "$s" | tr ' ' '\n' | sed '1d' | grep -v '^-' | grep -v '^dlx$' | head -n 1)"
      case "$pkg" in ?*@*) ;; *) [ -n "$pkg" ] && flag "unpinned package ($pkg): it runs whatever is published under that name today" ;; esac ;;
    "uvx "*|"pipx run "*)
      pkg="$(printf '%s\n' "$s" | tr ' ' '\n' | sed '1d' | grep -v '^-' | grep -v '^run$' | head -n 1)"
      case "$pkg" in *==*|*@*) ;; *) [ -n "$pkg" ] && flag "unpinned package ($pkg): it runs whatever is published under that name today" ;; esac ;;
  esac
}
# servers <kind id prefix> <json file> <jq path> <detail>
servers() {
  local name shown def a h
  server_lines "$2" "$3" > "$tmp/servers"
  while IFS="$US" read -r name shown def; do
    [ -n "$name" ] || continue
    run "$shown"; server_flags "$shown"
    # A command that runs a file from this project is pinned with that file's contents.
    h="$def"
    for a in $shown; do
      case "$a" in /*|-*) continue ;; esac
      if [ -f "$proj/$a" ]; then h="$h $(git hash-object "$proj/$a" 2>/dev/null)"; run "runs a file from this project: $a"; fi
    done
    entry mcp "$1$name" "$(printf '%s' "$h" | sha)" "$4"
  done < "$tmp/servers"
}

# plugin_path <name@marketplace> : where its files are, from the index or the documented cache
plugin_path() {
  local p="" name="${1%@*}" market="${1##*@}"
  if valid "$pdir/installed_plugins.json"; then
    # Whatever the index's exact shape: objects with an installPath, found under a key that is the
    # id. Version 2 keeps a list per id, one entry per scope it is installed in, so the entry for
    # this project wins (projectPath), then the user's, then the last one.
    p="$(jq -r --arg id "$1" --arg proj "$proj" --arg real "$(cd "$proj" && pwd -P)" '[paths(type == "object" and has("installPath")) as $p
      | select($p | map(tostring) | index($id) != null) | getpath($p)] as $e
      | ([$e[] | select((.projectPath // "") as $pp | $pp == $proj or $pp == $real)] | last)
        // ([$e[] | select((.scope // "user") == "user")] | last) // ($e | last)
      | .installPath // empty' "$pdir/installed_plugins.json" 2>/dev/null)"
  fi
  if [ -z "$p" ] || [ ! -d "$p" ]; then
    # shellcheck disable=SC2012  # newest version folder; names here hold no newlines
    p="$(ls -td "$cache/$market/$name"/*/ 2>/dev/null | head -n 1)"; p="${p%/}"
  fi
  if [ -n "$p" ] && [ -d "$p" ]; then printf '%s' "$p"; fi
}
# skill_runs <skill dir> : what loading or following the skill could execute
skill_runs() {
  local d="$1" f
  grep -o '!`[^`]*`' "$d/SKILL.md" 2>/dev/null | sed 's/^!`/runs on load: /; s/`$//' >> "$tmp/runs"
  awk '/^```!/ {on = 1; next} /^```/ {on = 0} on && NF {print "runs on load: " $0}' "$d/SKILL.md" 2>/dev/null >> "$tmp/runs"
  if grep -q '^hooks:' "$d/SKILL.md" 2>/dev/null; then run "defines its own hooks (frontmatter hooks:)"; fi
  (cd "$d" 2>/dev/null && find -L . -type f ! -name '*.md' ! -name .DS_Store | LC_ALL=C sort | while IFS= read -r f; do
     case "$f" in *.sh|*.bash|*.zsh|*.py|*.js|*.mjs|*.cjs|*.ts|*.rb|*.pl|*.php|*.ps1) echo "script: ${f#./}" ;;
       *) if [ -x "$f" ]; then echo "executable: ${f#./}"; fi ;; esac
   done) >> "$tmp/runs"
}

inventory() {
  local f id p v n d s files
  files="$(settings_files)"
  # ---- marketplaces the settings add ----
  if [ -n "$files" ]; then
    printf '%s\n' "$files" | tr '\n' '\0' | xargs -0 jq -cs 'map(.extraKnownMarketplaces // {}) | add // {} | to_entries[]' 2>/dev/null > "$tmp/markets"
    while IFS= read -r s; do
      [ -n "$s" ] || continue
      id="$(printf '%s' "$s" | jq -r .key)"
      run "source: $(printf '%s' "$s" | jq -c '.value.source // .value')"
      if printf '%s' "$s" | jq -e '(.value.source // {}) | (type == "object") and ((.source // "") | test("^(github|git|url)$")) and ((.ref // .sha // "") == "")' >/dev/null 2>&1; then
        flag "follows a branch (no ref): a push there changes what its plugins run here"
      fi
      entry marketplace "$id" "$(printf '%s' "$s" | jq -cS .value | sha)" ""
    done < "$tmp/markets"
    # ---- plugins enabled for this project ----
    printf '%s\n' "$files" | tr '\n' '\0' | xargs -0 jq -rs 'map(.enabledPlugins // {}) | add // {} | to_entries[] | select(.value == true) | .key' 2>/dev/null | LC_ALL=C sort > "$tmp/plugins"
    while IFS= read -r id; do
      [ -n "$id" ] || continue
      p="$(plugin_path "$id")"
      if [ -z "$p" ]; then
        flag "its files were not found, so only its name is pinned: a changed hook or script would not show"
        entry plugin "$id" unknown ""; continue
      fi
      v="$(jq -r '.version // "?"' "$p/.claude-plugin/plugin.json" 2>/dev/null)"
      if valid "$p/hooks/hooks.json"; then hook_commands "$p/hooks/hooks.json" .hooks | sed 's/^/hook, /' >> "$tmp/runs"; fi
      if valid "$p/.claude-plugin/plugin.json"; then
        hook_commands "$p/.claude-plugin/plugin.json" 'if (.hooks | type) == "object" then .hooks else {} end' | sed 's/^/hook, /' >> "$tmp/runs"
        server_names "$p/.claude-plugin/plugin.json" 'if (.mcpServers | type) == "object" then .mcpServers else {} end' >> "$tmp/runs"
      fi
      if valid "$p/.mcp.json"; then server_names "$p/.mcp.json" '(.mcpServers // .)' >> "$tmp/runs"; fi
      if [ -f "$p/.lsp.json" ]; then run "LSP servers (.lsp.json)"; fi
      if [ -f "$p/monitors/monitors.json" ]; then run "background monitors (monitors/monitors.json)"; fi
      if [ -d "$p/bin" ]; then n="$(find "$p/bin" -type f | grep -c .)"; if [ "$n" -gt 0 ]; then run "$n file(s) in bin/, on the shell's PATH while the plugin is on"; fi; fi
      n="$(grep -rl '!`' "$p/skills" "$p/commands" 2>/dev/null | grep -c .)"
      if [ "$n" -gt 0 ]; then run "$n skill or command file(s) that run a shell command as they load"; fi
      entry plugin "$id" "$(dir_hash "$p")" "version $v, $(where "$p")"
    done < "$tmp/plugins"
    # ---- hooks declared in settings files ----
    printf '%s\n' "$files" > "$tmp/settings"
    while IFS= read -r f; do
      if jq -e '(.hooks // {}) | length > 0' "$f" >/dev/null 2>&1; then
        hook_commands "$f" .hooks >> "$tmp/runs"
        case "$f" in "$proj/.claude/settings.json") flag "committed with the repo: anyone who can merge can change what runs on your machine" ;; esac
        entry hooks "$(where "$f")" "$(jq -cS .hooks "$f" | sha)" ""
      fi
    done < "$tmp/settings"
  fi
  # ---- MCP servers: the project's .mcp.json, and the ones added for this project or user ----
  if valid "$proj/.mcp.json"; then servers "project:" "$proj/.mcp.json" '(.mcpServers // {})' ".mcp.json"; fi
  if valid "$gjson"; then
    servers "local:" "$gjson" '(.projects[$p].mcpServers // {})' "$(where "$gjson"), this project"
    servers "user:" "$gjson" '(.mcpServers // {})' "$(where "$gjson")"
  fi
  # ---- skills that are not part of a plugin ----
  { find "$proj/.claude/skills" "$proj/.agents/skills" -maxdepth 2 -name SKILL.md 2>/dev/null | sed 's/^/project /'
    # Only ~/.claude/skills/<name>/. The skills claude.ai syncs in sit deeper, under synced/,
    # and update on their own: pinning them would report drift nobody caused, so they are left
    # out, and the scan says so.
    find "$cfg/skills" -maxdepth 2 -name SKILL.md 2>/dev/null | sed 's/^/user /'; } | LC_ALL=C sort > "$tmp/skills"
  while read -r s f; do
    [ -n "$f" ] || continue
    d="$(dirname "$f")"
    skill_runs "$d"
    entry skill "$s:$(where "$d")" "$(dir_hash "$d")" ""
  done < "$tmp/skills"
}

is_tracked() { git -C "$proj" ls-files --error-unmatch -- .harness/supply-lock.json >/dev/null 2>&1; }
strict() {
  local m="${HARNESS_MODE:-}"
  if [ -z "$m" ] && [ -f "$proj/.harness/mode" ]; then m="$(tr -d '[:space:]' < "$proj/.harness/mode")"; fi
  case "$m" in auto|parallel) return 0 ;; *) return 1 ;; esac
}

cmd="${1:-}"; [ $# -gt 0 ] && shift
case "$cmd" in
  scan)
    inventory > "$tmp/inv"
    n="$(grep -c . "$tmp/inv")"
    echo "# What this project's sessions can run that someone else wrote ($n item(s))"
    if [ "$n" -eq 0 ]; then echo "Nothing found: no enabled plugin, no MCP server, no settings hook, no skill outside a plugin."; exit 0; fi
    jq -rs 'group_by(.kind)[] | "\n## \(.[0].kind) (\(length))", (.[] |
        "- **\(.id)**\(if .detail != "" then " (" + .detail + ")" else "" end)  hash \(.hash[0:12])",
        (.runs[] | "    - runs: \(.)"), (.flags[] | "    - LOOK: \(.)"))' "$tmp/inv"
    echo
    echo "Not seen from here: plugins loaded with --plugin-dir, managed settings, and connectors and skills that claude.ai syncs in."
    ;;
  lock)
    is_tracked && die "git tracks .harness/supply-lock.json, so it is not this machine's lock. Remove it from the index (git rm --cached .harness/supply-lock.json) and lock again"
    strict && die "writing the lock is an approval, and this is $( [ -n "${HARNESS_MODE:-}" ] && echo "$HARNESS_MODE" || cat "$proj/.harness/mode" 2>/dev/null) mode with nobody to give it. Show the scan, and stop"
    mkdir -p "$proj/.harness" || die "cannot create $proj/.harness"
    [ -f "$proj/.harness/.gitignore" ] || printf '# harness .gitignore v0: written before a session set the folder up.\n*\n' > "$proj/.harness/.gitignore"
    inventory > "$tmp/inv"
    jq -s --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{version: 1, note: "Written by supply-lock.sh after the user looked at the scan. Local to this machine: never committed. Holds no secret values.", locked_at: $at, entries: .}' "$tmp/inv" > "$lock.tmp" \
      || { rm -f "$lock.tmp"; die "cannot write $lock"; }
    if git -C "$proj" rev-parse --is-inside-work-tree >/dev/null 2>&1 && ! git -C "$proj" check-ignore -q -- .harness/supply-lock.json 2>/dev/null; then
      ex="$(git -C "$proj" rev-parse --git-common-dir 2>/dev/null)"; case "$ex" in /*) ;; *) ex="$proj/$ex" ;; esac
      mkdir -p "$ex/info" 2>/dev/null && printf '%s\n' "$(git -C "$proj" rev-parse --show-prefix 2>/dev/null).harness/supply-lock.json" >> "$ex/info/exclude"
      if ! git -C "$proj" check-ignore -q -- .harness/supply-lock.json 2>/dev/null; then
        rm -f "$lock.tmp"; die "could not keep $lock out of git, so nothing was written"
      fi
    fi
    mv -f "$lock.tmp" "$lock" || die "cannot write $lock"
    echo "locked $(grep -c . "$tmp/inv") item(s) in .harness/supply-lock.json"
    ;;
  check)
    brief=0; [ "${1:-}" = --brief ] && brief=1
    if is_tracked || ! valid "$lock"; then
      [ "$brief" -eq 1 ] || echo "no lock for this project on this machine (run scan, look at it, then lock)"
      exit 3
    fi
    inventory | jq -r '[.kind, .id, .hash] | @tsv' | LC_ALL=C sort > "$tmp/now"
    jq -r '.entries[] | [.kind, .id, .hash] | @tsv' "$lock" | LC_ALL=C sort > "$tmp/then"
    awk -F'\t' 'NR == FNR { then[$1 FS $2] = $3; next }
      { k = $1 FS $2; seen[k] = 1
        if (!(k in then)) print "NEW\t" $1 "\t" $2; else if (then[k] != $3) print "CHANGED\t" $1 "\t" $2 }
      END { for (k in then) if (!(k in seen)) print "GONE\t" k }' "$tmp/then" "$tmp/now" | LC_ALL=C sort > "$tmp/drift"
    n="$(grep -c . "$tmp/drift")"
    if [ "$n" -eq 0 ]; then [ "$brief" -eq 1 ] || echo "no drift: $(grep -c . "$tmp/now") item(s) match the lock"; exit 0; fi
    if [ "$brief" -eq 1 ]; then
      head -n 6 "$tmp/drift" | awk -F'\t' '{ w = ($1 == "CHANGED") ? "changed since you locked it" : ($1 == "NEW") ? "new, not in the lock" : "gone"; print "- " $2 " " $3 ": " w }'
      if [ "$n" -gt 6 ]; then echo "- and $((n - 6)) more"; fi
    else
      awk -F'\t' '{ print $1 " " $2 " " $3 }' "$tmp/drift"
    fi
    exit 1
    ;;
  list)
    valid "$lock" || { echo "no lock"; exit 3; }
    jq -r '.entries[] | "\(.kind)\t\(.id)\t\(.hash[0:12])"' "$lock"
    ;;
  tracked) is_tracked ;;
  *) echo "usage: supply-lock.sh [--project <dir>] scan | lock | check [--brief] | list | tracked" >&2; exit 2 ;;
esac
