# shellcheck shell=bash disable=SC2154,SC2034
# How a project runs one test file. Sourced by bots/bug.sh and scripts/tests-first.sh, which set copy
# (the scratch copy), H (the project's .harness), tmp and die.
# Portable: bash 3.2 and BSD tools.

up() { local d="$1"; while :; do [ ! -e "$copy/$d/$2" ] || { printf '%s\n' "$d"; return 0; }; [ "$d" != . ] || return 1; d="$(dirname "$d")"; done; }
# test_command <test file> : sets t_dir and t_cmd (one word a line), how this project runs one test file.
# From the file's name and what is installed, never from what a model says.
test_command() {
  local f="$1" d b r=""
  t_dir=.; : > "$tmp/t_cmd"
  if [ -x "$H/checks/bot-test.sh" ] && [ ! -L "$H/checks" ]; then printf '%s\n' "$H/checks/bot-test.sh" "$f" > "$tmp/t_cmd"; return 0; fi
  case "$f" in
    *.ts|*.tsx|*.js|*.jsx|*.mjs|*.cjs|*.mts|*.cts)
      d="$(up "$(dirname "$f")" package.json)" || d=.
      for b in vitest jest; do
        if [ -x "$copy/$d/node_modules/.bin/$b" ]; then r="$copy/$d/node_modules/.bin/$b"; elif [ -x "$copy/node_modules/.bin/$b" ]; then r="$copy/node_modules/.bin/$b"; else continue; fi
        t_dir="$d"; f="${f#"$d"/}"
        if [ "$b" = vitest ]; then printf '%s\n' "$r" run "$f" > "$tmp/t_cmd"; else printf '%s\n' "$r" "$f" > "$tmp/t_cmd"; fi
        return 0
      done
      if [ ! -d "$copy/$d/node_modules" ] && [ ! -d "$copy/node_modules" ] && jq -e '(.dependencies // {}) + (.devDependencies // {}) | length > 0' "$copy/$d/package.json" >/dev/null 2>&1; then
        die "the packages are not installed in this checkout, so its tests cannot run. Install them and ask again"
      fi
      command -v node >/dev/null || return 1
      t_dir="$d"; printf '%s\n' node --test "${f#"$d"/}" > "$tmp/t_cmd" ;;
    *_test.go) t_dir="$(up "$(dirname "$f")" go.mod)" || return 1
      # Go runs a folder, so the file's own tests are named: its neighbours may fail for their own reasons
      r="$(sed -n 's/^func \(Test[A-Za-z0-9_]*\)(.*/\1/p' "$copy/$f" 2>/dev/null | tr '\n' '|' | sed 's/|$//')"
      f="$(dirname "$f")"; [ "$f" != "$t_dir" ] || f=.; printf '%s\n' go test ${r:+-run "^($r)\$"} "./${f#"$t_dir"/}" > "$tmp/t_cmd" ;;
    */tests/*.rs|tests/*.rs) t_dir="$(up "$(dirname "$f")" Cargo.toml)" || return 1; printf '%s\n' cargo test --test "$(basename "$f" .rs)" > "$tmp/t_cmd" ;;
    *.py) b=python3; for r in .venv/bin/python venv/bin/python; do [ ! -x "$copy/$r" ] || { b="$copy/$r"; break; }; done
      printf '%s\n' "$b" -m pytest -q "$f" > "$tmp/t_cmd" ;;
    *.sh|*.bash) printf '%s\n' bash "$f" > "$tmp/t_cmd" ;;
    *) return 1 ;;
  esac
}
# changed_in_copy : "<A, M or D> TAB <path>" for all that differs in the copy from what it started as.
# Not asked of the copy's own index, which prove.sh fills. It leaves its index in $tmp/changed.ix.
changed_in_copy() {
  local base; base="$(cat "$copy/.git/prove/base")" || return 1
  rm -f "$tmp/changed.ix"
  in_ix read-tree "$base" && in_ix add -A 2>/dev/null && in_ix diff-index --cached --no-renames --name-status "$base"
}
in_ix() { GIT_INDEX_FILE="$tmp/changed.ix" git -C "$copy" -c core.hooksPath=/dev/null -c core.excludesFile="$copy/.git/prove/exclude" -c core.quotePath=false "$@"; }
