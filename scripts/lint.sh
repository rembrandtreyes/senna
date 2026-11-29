#!/usr/bin/env bash
# Run shellcheck over every shell script in the repo, with the flags CLAUDE.md asks for. CI runs
# this after scripts/validate.sh; run it yourself before pushing a script change.
#   scripts/lint.sh            # every *.sh in the repo
#   scripts/lint.sh a.sh b.sh  # only these
# Exit 0 = clean, 1 = findings, 2 = shellcheck is not installed.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
command -v shellcheck >/dev/null || { echo "lint: shellcheck is not installed (brew install shellcheck, apt-get install shellcheck)"; exit 2; }
if [ $# -eq 0 ]; then
  # A plugin's common.sh is a synced copy of shared/common.sh (validate.sh checks they match).
  while IFS= read -r f; do set -- "$@" "$f"; done < <(find . -name '*.sh' -not -path './.git/*' \
    -not -path '*/node_modules/*' -not -path './plugins/*/hooks/scripts/common.sh' | LC_ALL=C sort)
fi
# -x follows `source`; SC1091 is the note for a sourced file it can't find from here.
if shellcheck -x -S warning -e SC1091 "$@"; then
  echo "lint: $# script(s) clean ($(shellcheck --version | sed -n 's/^version: //p'))"
else
  exit 1
fi
