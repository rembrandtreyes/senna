#!/usr/bin/env bash
# Fixture test for the review cap in core's worktree.sh (gap 11): a new worktree is refused while
# HARNESS_MAX_REVIEWS (default 3) of the user's own open pull requests wait for them. A stub gh
# answers the two REST calls. Run by scripts/validate.sh. Exit 0 = all pass, 1 = a check failed.
# shellcheck disable=SC2034  # variables set here are read inside the eval'd checks
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
  GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CEILING_DIRECTORIES HARNESS_MAX_REVIEWS
wt="$(cd "$(dirname "$0")/../.." && pwd)/plugins/core/scripts/worktree.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/worktree-cap-test.XXXXXX")" || exit 1
tmp="$(cd "$tmp" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$tmp"' EXIT; [ -n "${KEEP:-}" ] && echo "fixture: $tmp"
# Git reads an ignore file in XDG_CONFIG_HOME (or ~/.config) even so: an empty folder has none.
mkdir "$tmp/xdg"; export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$tmp/xdg" HARNESS_WT_NO_INSTALL=1
fails=0; checks=0
ok() { checks=$((checks + 1)); set +o pipefail; eval "$2"; set -- "$1" "$?"; set -o pipefail; [ "$2" -eq 0 ] || { echo "FAIL: $1 (exit $code; output: $(printf '%s' "$out" | head -c 500 | tr '\n' ' '))"; fails=$((fails + 1)); }; }

# Stub gh: `api user` prints $STUB_LOGIN; the pulls call prints $STUB_PRS, a file of
# "number<TAB>login<TAB>draft|ready<TAB>title<TAB>head branch" lines as --jq would. STUB_FAIL=1
# fails every call.
mkdir -p "$tmp/bin"
cat > "$tmp/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$STUB_LOG"
[ "${STUB_FAIL:-0}" = 1 ] && { echo "gh: HTTP 401" >&2; exit 1; }
case "$*" in
  "api user --jq .login") printf '%s\n' "$STUB_LOGIN" ;;
  "api --paginate repos/{owner}/{repo}/pulls?state=open&per_page=100 --jq "*) cat "$STUB_PRS" ;;
  *) echo "stub gh: unexpected: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$tmp/bin/gh"
export STUB_LOG="$tmp/gh.log" STUB_LOGIN=owner STUB_PRS="$tmp/prs.tsv"

r="$tmp/app"; mkdir -p "$r" && cd "$r" && git init -q && git symbolic-ref HEAD refs/heads/main &&
  git config user.email t@example.com && git config user.name t && echo x > a && git add a && git commit -qm init || exit 1
pr() { printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "${5:-br-$1}"; }
run() { out="$(PATH="$tmp/bin:$PATH" bash "$wt" "$1" 2>&1)"; code=$?; }
made() { [ -d "$tmp/app-wt-$1" ]; }

{ pr 11 owner ready "Add the export"; pr 12 owner draft "Fix the retry"; pr 13 someone ready "Theirs"; } > "$STUB_PRS"
run feat-a
ok "two of mine waiting (and one of someone else's): allowed" '[ "$code" -eq 0 ] && made feat-a'
ok "the user and the open pulls were asked through REST" 'grep -F "api user --jq .login" "$STUB_LOG" >/dev/null && grep -F "pulls?state=open&per_page=100" "$STUB_LOG" >/dev/null'

pr 14 owner draft "Rename the flag" >> "$STUB_PRS"
run feat-b
ok "three of mine waiting: refused with exit 3" '[ "$code" -eq 3 ] && ! made feat-b'
ok "the refusal lists my pull requests, not someone else's" 'printf "%s" "$out" | grep -F "#12 (draft) Fix the retry" >/dev/null && ! printf "%s" "$out" | grep -F "Theirs" >/dev/null'
ok "the refusal names the cap and who may change it" 'printf "%s" "$out" | grep -F "3 of your pull requests are open and waiting for you (HARNESS_MAX_REVIEWS=3)" >/dev/null && printf "%s" "$out" | grep -F "the user can raise the cap" >/dev/null'
ok "no branch was made for a refused worktree" '! git -C "$r" show-ref --verify --quiet refs/heads/feat-b'

out="$(HARNESS_MAX_REVIEWS=4 PATH="$tmp/bin:$PATH" bash "$wt" feat-c 2>&1)"; code=$?
ok "a raised cap lets it through" '[ "$code" -eq 0 ] && made feat-c'
out="$(HARNESS_MAX_REVIEWS=off PATH="$tmp/bin:$PATH" bash "$wt" feat-d 2>&1)"; code=$?
ok "off lets it through without asking gh" '[ "$code" -eq 0 ] && made feat-d'
out="$(HARNESS_MAX_REVIEWS=lots PATH="$tmp/bin:$PATH" bash "$wt" feat-e 2>&1)"; code=$?
ok "a cap that is not a number falls back to 3" '[ "$code" -eq 3 ] && printf "%s" "$out" | grep -F "using 3" >/dev/null && ! made feat-e'
out="$(HARNESS_MAX_REVIEWS=2 PATH="$tmp/bin:$PATH" bash "$wt" feat-f 2>&1)"; code=$?
ok "a lower cap refuses sooner" '[ "$code" -eq 3 ] && ! made feat-f'

out="$(STUB_FAIL=1 PATH="$tmp/bin:$PATH" bash "$wt" feat-g 2>&1)"; code=$?
ok "gh cannot answer: goes on, and says the cap was not checked" '[ "$code" -eq 0 ] && made feat-g && printf "%s" "$out" | grep -F "review cap (HARNESS_MAX_REVIEWS=3) was not checked" >/dev/null'
# A PATH with every command on it but gh.
nogh="$tmp/nogh"; mkdir -p "$nogh"
old_ifs="$IFS"; IFS=:; for d in $PATH; do IFS="$old_ifs"
  for p in "$d"/*; do t="${p##*/}"; [ "$t" = gh ] || [ -e "$nogh/$t" ] || { [ -f "$p" ] && [ -x "$p" ] && ln -s "$p" "$nogh/$t"; }; done
done; IFS="$old_ifs"
out="$(PATH="$nogh" "$(command -v bash)" "$wt" feat-h 2>&1)"; code=$?
ok "no gh at all: goes on, and says so" '[ "$code" -eq 0 ] && made feat-h && printf "%s" "$out" | grep -F "was not checked" >/dev/null'

# The cap is for new work: an existing branch goes on, and a PR from the branch asked for is not counted.
git -C "$r" branch feat-existing
{ pr 11 owner ready "A"; pr 12 owner draft "B"; pr 14 owner draft "C"; } > "$STUB_PRS"
run feat-existing
ok "three waiting, but the branch already exists: goes on" '[ "$code" -eq 0 ] && made feat-existing'
{ pr 11 owner ready "A"; pr 12 owner draft "B"; pr 15 owner draft "Its own" feat-own; } > "$STUB_PRS"
run feat-own
ok "three waiting, one of them from the branch asked for: that one is not counted" '[ "$code" -eq 0 ] && made feat-own'

: > "$STUB_PRS"; run feat-i
ok "nothing waiting: allowed, nothing said about the cap" '[ "$code" -eq 0 ] && made feat-i && ! printf "%s" "$out" | grep -F "HARNESS_MAX_REVIEWS" >/dev/null'

if [ "$fails" -gt 0 ]; then echo "worktree-cap: $fails of $checks checks failed"; exit 1; fi
echo "worktree-cap: $checks checks passed"
