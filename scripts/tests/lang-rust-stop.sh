#!/usr/bin/env bash
# Fixture test for lang-rust's Stop hook: which changed .rs files it counts as carrying a test, as
# seen through the one-time "no test changed" ask. A stub cargo (the hook exits early without one)
# logs its arguments and passes, so the ask is the only thing that can block. Files larger than a
# pipe holds are the case this guards: the hook once piped them into `grep -q`, which leaves at
# the first match, and under pipefail the cut-off writer read as "no test". Pipes hook JSON into
# the hook with CLAUDE_PROJECT_DIR set to a throwaway repo.
# Run by scripts/validate.sh. Exit 0 = all pass, 1 = a check failed.
# shellcheck disable=SC2034  # variables set here are read inside the eval'd checks
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES HARNESS_MODE HARNESS_TEST_NUDGE \
  HARNESS_CLIPPY_FLAGS CLAUDE_PROJECT_DIR
hook="$(cd "$(dirname "$0")/../.." && pwd)/plugins/lang-rust/hooks/scripts/on-stop.sh"
sh_bin=bash; [ -x /bin/bash ] && sh_bin=/bin/bash
tmp="$(mktemp -d "${TMPDIR:-/tmp}/lang-rust-stop-test.XXXXXX")" || exit 1
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT
[ -n "${KEEP:-}" ] && echo "fixture: $tmp"
fails=0; checks=0

# The stub is first on PATH, ahead of any real cargo on the machine.
# Git reads an ignore file in XDG_CONFIG_HOME (or ~/.config) even so: an empty folder has none.
mkdir "$tmp/xdg"; export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 HOME="$tmp/home" XDG_CONFIG_HOME="$tmp/xdg" CARGO_LOG="$tmp/cargo.log"
export PATH="$tmp/bin:$PATH"
mkdir -p "$tmp/bin" "$tmp/repo" "$HOME" && cd "$tmp/repo" || exit 1
r="$(pwd -P)"
cat > "$tmp/bin/cargo" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$CARGO_LOG"
exit 0
EOF
chmod +x "$tmp/bin/cargo"

git init -q && git symbolic-ref HEAD refs/heads/main
git config user.email t@example.com; git config user.name t; git config commit.gpgsign false
mkdir -p src
printf '[package]\nname = "fixture"\nversion = "0.1.0"\nedition = "2021"\n' > Cargo.toml
# The project has Rust tests already, so the ask is live.
cat > src/lib.rs <<'EOF'
pub mod grow;
pub mod util;

#[cfg(test)]
mod tests {
    #[test]
    fn it_works() {}
}
EOF
echo 'pub fn util() -> u32 { 1 }' > src/util.rs
echo 'pub fn grow() -> u32 { 1 }' > src/grow.rs
git add -A && git commit -qm init

# body <n> : n lines of plain Rust source with no test in them, about 40 bytes a line
body() { awk -v n="$1" 'BEGIN { for (i = 0; i < n; i++) printf "pub fn generated_%06d() -> u32 { %d }\n", i, i }'; }
big=8000  # about 320 KB: several times what a pipe holds on Linux (64 KB) or macOS (16-64 KB)

# pipefail is off while a check runs: with it on, `printf ... | grep -q x` fails when grep finds x
# and leaves before printf has written its last line, which happens on a busy machine.
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1"; fails=$((fails + 1)); }; }
# run : the hook as an interactive Stop, from a clean slate (the ask is otherwise made once per
# set of files); sets code and err, and calls (the stub cargo's log)
run() {
  rm -f "$CARGO_LOG" .harness/.test-nudge-rust .harness/.stop-attempts-rust
  err="$(printf '{"hook_event_name":"Stop","stop_hook_active":false}' \
    | CLAUDE_PROJECT_DIR="$r" HARNESS_MODE=interactive "$sh_bin" "$hook" 2>&1 >/dev/null)"
  code=$?
  calls="$(cat "$CARGO_LOG" 2>/dev/null)"
}
asked() { grep -q '### no test changed (rust)' <<<"$err"; }
size() { wc -c < "$1" | tr -d ' '; }

# Control: a source change with no test is asked about, so a quiet hook below means a test was seen.
echo 'pub fn util() -> u32 { 2 }' > src/util.rs
run
ok "source change, no test: the hook ran the stub cargo" 'printf "%s\n" "$calls" | grep -q "^clippy "'
ok "source change, no test: asked, blocks" '[ "$code" -eq 2 ] && asked'
ok "source change, no test: the ask names the file" 'printf "%s\n" "$err" | grep -qx -- "- src/util.rs"'
git checkout -q -- src/util.rs

# A new file larger than a pipe holds, with a test on its first line, carries a test.
{ echo '#[test]'; echo 'fn big_new() {}'; body "$big"; } > src/big.rs
run
ok "new big file: larger than a pipe holds" '[ "$(size src/big.rs)" -gt 200000 ]'
ok "new big file with a test at the top: not asked" '! asked'
ok "new big file with a test at the top: exit 0, quiet" '[ "$code" -eq 0 ] && [ -z "$err" ]'
ok "new big file with a test at the top: checked with clippy" 'printf "%s\n" "$calls" | grep -q "^clippy "'

# The same file without the test is source with no test: still asked.
body "$big" > src/big.rs
run
ok "new big file with no test: asked, blocks" '[ "$code" -eq 2 ] && asked'
rm -f src/big.rs

# A tracked file whose change adds more than a pipe holds, starting with a test, carries a test.
{ echo '#[test]'; echo 'fn grown() {}'; body "$big"; echo 'pub fn grow() -> u32 { 1 }'; } > src/grow.rs
run
ok "big change to a tracked file: larger than a pipe holds" '[ "$(git diff HEAD -- src/grow.rs | wc -c | tr -d " ")" -gt 200000 ]'
ok "big change to a tracked file, adding a test at the top: not asked" '! asked && [ "$code" -eq 0 ]'
git checkout -q -- src/grow.rs

# A new file under tests/ is a test change, so a source change beside it is not asked about.
mkdir -p tests
body "$big" > tests/big.rs
echo 'pub fn util() -> u32 { 3 }' > src/util.rs
run
ok "source change with a new file under tests/: not asked" '! asked && [ "$code" -eq 0 ]'

if [ "$fails" -gt 0 ]; then echo "lang-rust-stop: $fails of $checks checks failed"; exit 1; fi
echo "lang-rust-stop: $checks checks passed"
