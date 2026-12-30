#!/usr/bin/env bash
# Stop: SLOW checks, only if TS/JS files changed.
#   interactive: typecheck
#   parallel/auto: typecheck + tests (tests that already failed before the change don't block)
# Typecheck: tsc --noEmit in the nearest tsconfig.json's folder, with that folder's
# tsconfig.typecheck.json when it has one.
# Project override: .harness/checks/ts-stop.sh
source "$(dirname "$0")/common.sh"

changed="$(changed_files ts tsx js jsx mjs cjs mts cts)"
[ -n "$changed" ] || { stop_passed ts; exit 0; }
root="$(project_dir)"

# Source changed with no test change: ask once (skipped if the project has no JS/TS tests yet).
src=""; tst=""
while IFS= read -r f; do
  case "$f" in
    */node_modules/*|*/dist/*|*/.next/*) ;;
    */__tests__/*|*.test.*|*.spec.*|*/e2e/*|*/tests/*|*/test/*) tst="$tst$f
" ;;
    *.d.ts|*.config.*|*.stories.*|*/.*) ;;
    *) src="$src$f
" ;;
  esac
done <<< "$changed"
has_tests="$(git -C "$root" ls-files 2>/dev/null | grep -m1 -E '(\.(test|spec)\.[cm]?[jt]sx?$|(^|/)(__tests__|e2e)/)')"
test_nudge ts "${src%
}" "$tst" "$has_tests"

if run_override ts-stop; then finish_stop ts; fi

pm_for() {
  local d
  d="$(find_up "$1" pnpm-lock.yaml)" && { echo pnpm; return; }
  d="$(find_up "$1" bun.lockb)" && { echo bun; return; }
  d="$(find_up "$1" bun.lock)" && { echo bun; return; }
  d="$(find_up "$1" yarn.lock)" && { echo yarn; return; }
  echo npm
}

tsdirs=""; pkgdirs=""
while IFS= read -r f; do
  case "$f" in */node_modules/*|*/dist/*|*/.next/*) continue ;; esac
  d="$(dirname "$f")"
  t="$(find_up "$d" tsconfig.json)" && case " $tsdirs " in *" $t "*) ;; *) tsdirs="$tsdirs $t" ;; esac
  p="$(find_up "$d" package.json)" && case " $pkgdirs " in *" $p "*) ;; *) pkgdirs="$pkgdirs $p" ;; esac
done <<< "$changed"

for t in $tsdirs; do
  tsc=""
  for d in "$t" "$root"; do [ -x "$d/node_modules/.bin/tsc" ] && { tsc="$d/node_modules/.bin/tsc"; break; }; done
  [ -n "$tsc" ] || continue
  # A project with a tsconfig.typecheck.json typechecks with it, often because tsconfig.json's
  # include reaches files outside its rootDir. tsc then stops at those config errors (TS6059)
  # without checking any types, so check it the way the project does.
  if [ -f "$t/tsconfig.typecheck.json" ]; then
    run_new "typecheck (tsconfig.typecheck.json)" "$t" "$tsc" --noEmit -p tsconfig.typecheck.json
  else
    run_new "typecheck" "$t" "$tsc" --noEmit -p .
  fi
done

if is_strict; then
  for p in $pkgdirs; do
    has_test="$(jq -r '.scripts.test // empty' "$p/package.json" 2>/dev/null)"
    [ -n "$has_test" ] || continue
    case "$has_test" in *"no test specified"*) continue ;; esac
    pm="$(pm_for "$p")"
    run_new "tests" "$p" env CI=true "$pm" run test
  done
fi

finish_stop ts
