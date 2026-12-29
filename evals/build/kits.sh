#!/usr/bin/env bash
# Put every contestant's kit in one folder for run.sh, each at its latest version and installed
# the way its own docs say:
#   evals/build/kits.sh <dir> [arm...]      # default: every arm in arms/
# For each arm it writes <dir>/<arm>/plugins/<name> (loaded with --plugin-dir), <dir>/<arm>/home.tar
# (the home folder a build starts from) and a line in <dir>/versions.tsv. Run it right before a
# round, so nobody is measured at an old version. No model is called; it needs the network, and
# Bun for gstack. Where gstack can't download its browser, set GSTACK_CHROMIUM_PATH to one that is
# installed: it goes into <dir>/gstack/env, which run.sh sets for that arm. Exit 0 = every kit is ready, 1 = one could not be set up.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; root="$(cd "$here/../.." && pwd)"
dir="${1:?usage: kits.sh <dir> [arm...]}"; shift
mkdir -p "$dir" && dir="$(cd "$dir" && pwd)" || exit 1
if [ $# -eq 0 ]; then for f in "$here"/arms/*.txt; do f="${f##*/}"; set -- "$@" "${f%.txt}"; done; fi
# note <arm> <version> <commit> : replace the arm's line
note() {
  { grep -v "^$1	" "$dir/versions.tsv" 2>/dev/null; printf '%s\t%s\t%s\n' "$1" "$2" "$3"; } > "$dir/versions.new" \
    && mv "$dir/versions.new" "$dir/versions.tsv"
}
# clone <owner/repo> <dir>
clone() { git clone -q --depth 1 "https://github.com/$1.git" "$2" || { echo "kits: could not clone $1" >&2; return 1; }; }
bad=0
for arm in "$@"; do
  [ -f "$here/arms/$arm.txt" ] || { echo "kits: no arms/$arm.txt" >&2; exit 1; }
  k="$dir/$arm"; rm -rf "${k:?}"; mkdir -p "$k/plugins" "$k/home"; v=none; c=none; done=1
  case "$arm" in
    plain) ;;
    senna)
      for p in core plan ops lang-ts; do cp -R "$root/plugins/$p" "$k/plugins/$p" || done=0; done
      v="$(jq -r .version "$root/plugins/core/.claude-plugin/plugin.json")"
      c="$(git -C "$root" rev-parse --short HEAD)$([ -z "$(git -C "$root" status --porcelain -- plugins)" ] || echo +changes)" ;;
    pstack)
      if clone michael-denyer/pstack-claude "$k/src"; then
        cp -R "$k/src/plugins/pstack" "$k/plugins/pstack" || done=0
        v="$(jq -r '.version // "?"' "$k/src/plugins/pstack/package.json")"
      else done=0; fi ;;
    pocock)
      if clone mattpocock/skills "$k/src"; then
        cp -R "$k/src" "$k/plugins/pocock" && rm -rf "${k:?}/plugins/pocock/.git" || done=0
        v="$(jq -r '.version // "?"' "$k/src/.claude-plugin/plugin.json")"
      else done=0; fi ;;
    gstack)
      # Its skills name ~/.claude/skills/gstack, so it is installed in this arm's own home, at the
      # path run.sh will use: setup writes links to that path.
      g="$k/home/.claude/skills/gstack"; mkdir -p "$k/home/.claude/skills"
      if clone garrytan/gstack "$g" && (cd "$g" && HOME="$k/home" ./setup --yes) > "$k/setup.log" 2>&1; then
        v="$(cat "$g/VERSION" 2>/dev/null || echo '?')"; c="$(git -C "$g" rev-parse --short HEAD)"
        # Setup calls itself done without a browser, but then half of gstack's checking is off.
        if [ -n "${GSTACK_CHROMIUM_PATH:-}" ]; then echo "GSTACK_CHROMIUM_PATH=$GSTACK_CHROMIUM_PATH" > "$k/env"
        elif grep -q "^Browser unavailable" "$k/setup.log"; then echo "kits: gstack has no browser: set GSTACK_CHROMIUM_PATH to an installed Chromium" >&2; done=0; fi
      else echo "kits: gstack's setup failed, see $k/setup.log" >&2; done=0; fi ;;
    *) echo "kits: no setup for $arm" >&2; done=0 ;;
  esac
  [ -d "$k/src" ] && { c="$(git -C "$k/src" rev-parse --short HEAD)"; rm -rf "${k:?}/src"; }
  # Claude Code answers a command it doesn't know and goes on, so a kit that dropped one would lose a step unseen.
  for x in $(sed -n 's|^/\([A-Za-z0-9:_-]*\).*|\1|p' "$here/arms/$arm.txt"); do
    n="${x##*:}"; [ -e "$k/home/.claude/skills/$n/SKILL.md" ] ||
      [ -n "$(find "$k/plugins" -path "*/$n/SKILL.md" -o -path "*/commands/$n.md" 2>/dev/null)" ] ||
      { echo "kits: $arm has no /$x, which arms/$arm.txt types: see what its docs say now" >&2; done=0; }
  done
  tar -c -C "$k/home" -f "$k/home.tar" . || done=0
  if [ "$done" = 1 ]; then note "$arm" "$v" "$c"; echo "ready: $arm $v ($c)"; else rm -f "$k/home.tar"; bad=1; fi
done
exit "$bad"
