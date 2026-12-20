#!/usr/bin/env bash
# anchor-check.sh [--project <dir>] [--ref <commit>] [report-file]
# Checks that each finding in a review report points at code that is there. A finding is a bullet
# ("- " or "1. ") whose text names a location, path:line (the first one in the bullet is its
# anchor). The lines under it, up to the next bullet at the same or a lower indent, may hold
#   Quote: `<the code at that line, copied exactly>`
# For each finding:
#   ok              the file and line exist, and the quote is on that line or within 3 of it
#   relocated       the quote is in the file, but not near the line named (or the line is past the
#                   end); printed with the line that has it, the one nearest the line named
#   no-quote        the file and line exist; there is no quote to check (or it is under 4 characters)
#   no-file         no such file
#   no-line         the file is shorter than the line named, and the quote is not in it
#   quote-mismatch  the quote is nowhere in the file
# Whitespace is collapsed on both sides before comparing, and a quote may be part of a line.
# Paths are read from the repository root (as git diff names them), else from the project folder.
# A path that is neither is matched against the ends of the repository's paths, so a bare
# route.ts means every route.ts; each is checked and the best result counts. A "(" before a
# name is prose, not path. Without --ref the files are read from the work tree; with --ref, as
# they are at that commit (a pull request that is not checked out). The report comes from the
# file named, or stdin.
# Prints one line per finding: <status> TAB <path:line> TAB <the finding's first 100 characters>,
# then a count. The path:line is the file and line the check settled on; it stays as written when
# nothing was found, or when several files have the line and there is no quote to choose one.
# Exit 0 = every location checked out (ok, relocated or no-quote); 1 = at least one no-file,
# no-line or quote-mismatch; 2 = could not check (not a git repository, an unknown --ref).
# /vet moves the failures to a "Dropped" list in its report instead of acting on them, and reads
# a relocated finding at the line printed.
# Portable: bash 3.2 and BSD tools.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

proj=""; ref=""
while [ $# -gt 0 ]; do
  case "$1" in
    --project) proj="${2:?--project needs a directory}"; shift 2 ;;
    --ref) ref="${2:?--ref needs a commit}"; shift 2 ;;
    -h|--help) sed -n '2,23p' "$0"; exit 0 ;;
    *) break ;;
  esac
done
[ -n "$proj" ] || proj="${CLAUDE_PROJECT_DIR:-$(pwd)}"
proj="$(cd "$proj" 2>/dev/null && pwd)" || { echo "anchor-check: no such project folder" >&2; exit 2; }
top="$(git -C "$proj" rev-parse --show-toplevel 2>/dev/null)" || { echo "anchor-check: not a git repository" >&2; exit 2; }
if [ -n "$ref" ] && ! git -C "$top" rev-parse --verify -q "$ref^{commit}" >/dev/null; then
  echo "anchor-check: unknown commit $ref" >&2; exit 2
fi
tmp="$(mktemp -d "${TMPDIR:-/tmp}/anchor-check.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT
trap 'exit 143' TERM INT HUP
if [ $# -gt 0 ]; then cat -- "$1" > "$tmp/report" || exit 2; else cat > "$tmp/report"; fi

# 1. The findings: three lines each, its anchor, quote (maybe empty) and first line. Not one line
# split on a separator: read collapses runs of a tab, so an empty quote would vanish, and bash 3.2
# mishandles \001 in IFS (it is the shell's own quoting byte).
awk '
  function indent(s) { match(s, /^[ \t]*/); return RLENGTH }
  function flush() { if (have) printf "%s\n%s\n%s\n", anchor, quote, first; have = 0; quote = "" }
  {
    line = $0
    if (line ~ /^[ \t]*([-*]|[0-9]+\.)[ \t]/) {
      ind = indent(line)
      # a bullet nested deeper than the open finding belongs to it
      if (have && ind > find) { q = line } else {
        flush()
        if (match(line, /[A-Za-z0-9_.\/@()\[\]+-]*[A-Za-z0-9_\/@()\[\]+-]\.[A-Za-z0-9]+:[0-9]+/)) {
          anchor = substr(line, RSTART, RLENGTH); have = 1; find = ind
          # "(route.ts:12" or "[route.ts:12": the bracket opens the prose, not the path
          o = anchor; no = gsub(/\(/, "", o); nc = gsub(/\)/, "", o)
          while (no > nc && anchor ~ /^\(/) { anchor = substr(anchor, 2); no-- }
          o = anchor; no = gsub(/\[/, "", o); nc = gsub(/\]/, "", o)
          while (no > nc && anchor ~ /^\[/) { anchor = substr(anchor, 2); no-- }
          first = line; sub(/^[ \t]*([-*]|[0-9]+\.)[ \t]+/, "", first); gsub(/\t/, " ", first)
          first = substr(first, 1, 100)
        }
        next
      }
    } else { q = line }
    if (have && q ~ /^[ \t]*Quote:/) {
      sub(/^[ \t]*Quote:[ \t]*/, "", q)
      if (q ~ /^`/) {
        match(q, /^`+/); n = RLENGTH; t = q; sub(/[ \t]+$/, "", t)
        if (t ~ /`$/) { sub(/^`+/, "", q); sub(/`+[ \t]*$/, "", q) }
        else {
          # text after the code span ("Quote: `x` · found by ..."): the span ends at the first run
          # of exactly as many backticks as opened it, as in Markdown
          rest = substr(q, n + 1); body = ""; q = rest
          while (match(rest, /`+/)) {
            if (RLENGTH == n) { q = body substr(rest, 1, RSTART - 1); break }
            body = body substr(rest, 1, RSTART + RLENGTH - 1); rest = substr(rest, RSTART + RLENGTH)
          }
        }
      }
      else if (q ~ /^"/) { sub(/^"/, "", q); sub(/"[ \t]*$/, "", q) }
      # an ellipsis at either end marks part of a line, and is not in the code
      sub(/^[ \t]*(…|\.\.\.)[ \t]*/, "", q); sub(/[ \t]*(…|\.\.\.)[ \t]*$/, "", q)
      gsub(/\t/, " ", q); quote = q
    }
  }
  END { flush() }' "$tmp/report" > "$tmp/findings"

# 2. Each one against the code
pre="$(git -C "$proj" rev-parse --show-prefix 2>/dev/null)"
is_file() { # is_file <path from the root>
  if [ -n "$ref" ]; then [ "$(git -C "$top" cat-file -t "$ref:$1" 2>/dev/null)" = blob ]
  else [ -f "$top/$1" ] && [ ! -L "$top/$1" ]; fi
}
fetch() { # fetch <path from the root>: the file's text into $tmp/file
  if [ -n "$ref" ]; then git -C "$top" show "$ref:$1" > "$tmp/file" 2>/dev/null
  else cp "$top/$1" "$tmp/file" 2>/dev/null; fi
}
listed=0
n=0; bad=0
while IFS= read -r anchor && IFS= read -r quote && IFS= read -r first; do
  n=$((n + 1))
  path="${anchor%:*}"; ln="${anchor##*:}"; path="${path#"$top"/}"; path="${path#./}"
  # The files the path can mean: itself, from the root or the project; else every file whose path
  # ends with it on a / (a bare route.ts, or api/x/route.ts in a monorepo)
  : > "$tmp/cands"
  for p in "$path" "$pre$path"; do is_file "$p" && { printf '%s\n' "$p" > "$tmp/cands"; break; }; done
  if [ ! -s "$tmp/cands" ]; then
    if [ "$listed" -eq 0 ]; then
      if [ -n "$ref" ]; then git -C "$top" -c core.quotePath=false ls-tree -r --name-only "$ref" > "$tmp/files" 2>/dev/null
      else git -C "$top" -c core.quotePath=false ls-files --cached --others --exclude-standard > "$tmp/files" 2>/dev/null; fi
      listed=1
    fi
    P="$path" awk '{ p = ENVIRON["P"]; n = length($0); m = length(p)
      if (n > m && substr($0, n - m) == "/" p) print }' "$tmp/files" > "$tmp/cands"
  fi
  # Each candidate; the best result counts: ok, relocated, no-quote, quote-mismatch, no-line
  st=no-file; loc="$anchor"; rank=9; ties=0
  while IFS= read -r c; do
    is_file "$c" && fetch "$c" || continue
    res="$(QUOTE="$quote" awk -v ln="$ln" '
      function norm(s) { gsub(/[ \t\r]+/, " ", s); sub(/^ /, "", s); sub(/ $/, "", s); return s }
      { line[NR] = $0 }
      END {
        q = norm(ENVIRON["QUOTE"]); there = (ln >= 1 && ln <= NR)
        if (length(q) < 4) { print (there ? "no-quote" : "no-line") " " ln; exit }
        if (there) for (i = ln - 3; i <= ln + 3; i++) if (i >= 1 && i <= NR && index(norm(line[i]), q) > 0) { print "ok " ln; exit }
        # not near the line named: the quote anywhere in the file, nearest that line
        at = 0
        for (i = 1; i <= NR; i++) if (index(norm(line[i]), q) > 0) { d = i - ln; if (d < 0) d = -d; if (!at || d < far) { at = i; far = d } }
        if (at) { print "relocated " at; exit }
        print (there ? "quote-mismatch" : "no-line") " " ln
      }' "$tmp/file")"
    s="${res% *}"; l="${res##* }"
    case "$s" in ok) r=1 ;; relocated) r=2 ;; no-quote) r=3 ;; quote-mismatch) r=4 ;; *) r=5 ;; esac
    if [ "$r" -lt "$rank" ]; then rank=$r; st="$s"; loc="$c:$l"; ties=1
    elif [ "$r" -eq "$rank" ]; then ties=$((ties + 1)); fi
  done < "$tmp/cands"
  # several files fit no better than "the line exists": which one is meant is not known
  [ "$ties" -gt 1 ] && [ "$rank" -gt 2 ] && loc="$anchor"
  case "$st" in no-file|no-line|quote-mismatch) bad=$((bad + 1)) ;; esac
  printf '%s\t%s\t%s\n' "$st" "$loc" "$first"
done < "$tmp/findings"
echo "anchor-check: $n finding(s), $bad whose location did not check out"
[ "$bad" -eq 0 ]
