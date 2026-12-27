#!/usr/bin/env bash
# PreToolUse(Bash) and PreSkillShellCommand: block destructive or irreversible commands. Exit 2 =
# blocked, stderr is shown to Claude. Extend per project with .harness/blocked-commands.txt
# (one extended regex per line) or globally with HARNESS_EXTRA_BLOCK_REGEX.
# PreSkillShellCommand (Claude Code 2.1.332+) covers the commands a skill or command injects as it
# loads (!`cmd` and ```! blocks), which never reach PreToolUse. Both events put the command in
# tool_input.command; the skill event adds command_name, the skill that is loading.
# Fails closed: hooks.json sets onFailure "block", and with HARNESS_FAIL_CLOSED common.sh blocks
# when jq is missing or the input can't be read, so a guard that can't run never means "allowed".
# shellcheck disable=SC2034  # read by common.sh, sourced on the next line
HARNESS_FAIL_CLOSED=1
source "$(dirname "$0")/common.sh"

cmd="$(jget '.tool_input.command')"
[ -n "$cmd" ] || exit 0
root="$(project_dir)"

skill="$(jget '.command_name')"
block() {
  if [ "$(jget '.hook_event_name')" = PreSkillShellCommand ]; then
    echo "Blocked by harness guard: $1 (a command that /${skill:-a skill} injects as it loads: $(printf '%s' "$cmd" | tr '\n' ' ' | cut -c1-120))" >&2
    echo "The skill loaded without it. Do not run it by another route; tell the user what the skill tried to run." >&2
  else
    echo "Blocked by harness guard: $1" >&2
    echo "If this is genuinely needed, explain why and ask the user to run it themselves." >&2
  fi
  exit 2
}

# Three views of the command, each with quote characters dropped (so `git push origin "main"` and
# `gh pr "ready"` read as what the shell runs) and a backslash-newline joined:
#   c    one line. The rules that look anywhere in the command use this.
#   cl   lines kept apart (a newline becomes ;). The rm and push rules use this, so a command is
#        not judged by words on another line. c and cl are made from seen (below): the command
#        without the text that certainly runs nothing.
#   clj  parsed: one line per command the shell would run. Text inside quotes stays with its
#        command (its newlines and ; & | become spaces), and so does a heredoc body. A command
#        substitution, $( ) or backticks, is a command of its own and comes out on its own line,
#        with its own quotes, so `echo "$(gh pr merge 1)"` is judged and a commit message that
#        only names the command is not. A heredoc body stays whole with its command, so a script
#        fed to a shell is judged whole. A # comment is cut off as text of its own; what follows
#        it on the line is still split at ; & |, so nothing after a separator hides behind one.
#        A quote, substitution or heredoc that never closes is not trusted: the lines it would
#        have swallowed are also printed one by one, so they are judged as commands.
#        The pull-request rules use this view.
#   the same parse, for reading (parse 1): the .env rule's view, of seen. It has to tell a file
#        from a word in a search pattern, so a space inside quotes comes out as \002 and a
#        separator inside quotes as \003, and a heredoc body comes out one line at a time,
#        without its comments.
# In every view a ) < > or backtick gets a space each side and a ( one after it, so the last word
# of a subshell, or a word with a redirect stuck to it, is still a word to the rules:
# (gh pr merge), git push -f>/dev/null, (sudo ls).
# flat joins a line that ends in a backslash to the next. Two backslashes are a backslash, not a
# continuation, so they are set aside while the joining is done.
# (bash 5.2 would otherwise read the backslashes in the text put back as escapes.)
shopt -u patsub_replacement 2>/dev/null || true
bsnl="\\"$'\n'
two='\\'; held=$'\001\001'
join() { flat="${1//"$two"/$held}"; flat="${flat//"$bsnl"/ }"; flat="${flat//"$held"/$two}"; }
# A quoted directory after -C may hold spaces; it becomes one word before the quotes go. A
# "directory" with ; & | or a substitution in it is two quoted strings with a command between
# them, and is left as it is.
# The same for a quoted git setting after -c (git -c user.name="A B" push): only after git, and
# only the key=value shape of a setting, so the script given to `bash -c "..."` is never taken
# for one.
GITC='(git[[:space:]]+([^;&|]*[[:space:]])?)-c[[:space:]]+'
KEY='[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)+='
DQ='([^";&|$`]|\$[^("])*'
SQ="[^';&|]*"
dirq() { sed -E -e 's/-C[[:space:]]+"'"$DQ"'"/-C QUOTED_DIR/g' -e "s/-C[[:space:]]+'$SQ'/-C QUOTED_DIR/g" \
  -e ':a' -e 's/'"$GITC$KEY"'"'"$DQ"'"/\1-c QUOTED_SETTING/' -e 'ta' -e ':b' -e 's/'"$GITC"'"'"$KEY$DQ"'"/\1-c QUOTED_SETTING/' -e 'tb' \
  -e ':c' -e "s/$GITC$KEY'$SQ'/\\1-c QUOTED_SETTING/" -e 'tc' -e ':d' -e "s/$GITC'$KEY$SQ'/\\1-c QUOTED_SETTING/" -e 'td'; }
strip() { dirq | tr -d "\"'"; }
spread() { tr '\t' ' ' | sed -e 's/[)<>`]/ & /g' -e 's/(/( /g' | tr -s ' '; }
# cx is the command as a project's own rules have always seen it: quotes dropped, nothing else.
join "$cmd"
cx=" $(printf '%s' "$flat" | tr '\n' ' ' | tr -d "\"'" | tr -s ' ') "

# seen: the command with text that certainly runs nothing taken out. The rules that look for a
# destructive command anywhere in the text read this, so that a comment, a commit message, a
# search or a note may name such a command. It only ever takes these out, and leaves a _ :
#   - comments, and the lines of a heredoc or a quoted script that hold only a comment
#   - quoted text after -m of git commit, tag, notes, merge or stash, or after --body, --title and
#     the like of gh pr, issue and release; a heredoc given to either
#   - quoted text of echo, printf, a search (grep, rg, git grep, git log) or gh api, where all of
#     it goes to the screen or into a document: no pipe but into a filter, no file, no function,
#     no substitution around it
#   - what cat or echo writes to a document (.md and the like), as long as everything beside it
#     only lists, prints or commits: a document that is run, copied or taken apart is a script
# Never what stands outside quotes, and never a substitution inside them. What it is not sure of
# (a quote that never closes, a nested \${ }, a heredoc it cannot follow) leaves the whole command
# as it was, and so does awk failing: the rules then refuse a mention, and never miss a command.
blank() { printf '%s\n' "$cmd" | awk '
  function cut(s) {
    while (match(s, /^[ \t]*((then|do|else|elif|if|while|until|!|time|\{)[ \t]+|[A-Za-z_][A-Za-z0-9_]*=[^ \t]*[ \t]+)/)) s = substr(s, RLENGTH + 1)
    sub(/^[ \t]+/, "", s); return s
  }
  # kind of a quoted string that opens after <statement so far>: 1 a message, 2 printed or searched for, 0 neither
  function kindof(s) {
    if (s ~ />[ \t]*$/) return 0
    s = cut(s)
    if (s ~ /^git([ \t]+(-[Cc][ \t]+[^ \t]+|-[^-Cc \t][^ \t]*|--[^ \t]+))*[ \t]+(commit|tag|notes|merge|stash)[ \t]/ && s ~ /[ \t](-[A-Za-z]*m[ \t]*|--message(=|[ \t]+))$/) return 1
    if (s ~ /^gh([ \t]+(-R|--repo)[ \t]+[^ \t]+)*[ \t]+(pr|issue|release)[ \t]+(create|new|comment|edit|review|close|merge|reopen)[ \t]/ && s ~ /[ \t](-[btnc][ \t]*|--(body|title|notes|comment|subject)(=|[ \t]+))$/) return 1
    if (d > 0) return 0
    if (s ~ /^printf[ \t]+-v/ || s ~ /[ \t](-O|--open-files-in-pager=|--(pager|pre)(=|[ \t]+))$/) return 0
    if (s ~ /^(echo|printf|grep|egrep|fgrep|rg|ag)[ \t]/) return 2
    if (s ~ /^git([ \t]+(-[Cc][ \t]+[^ \t]+|-[^-Cc \t][^ \t]*|--[^ \t]+))*[ \t]+(grep|log|show|diff)[ \t]/) return 2
    if (s ~ /^gh([ \t]+(-R|--repo)[ \t]+[^ \t]+)*[ \t]+api[ \t]/) return 2
    return 0
  }
  # put <text> <kind> : the next piece of the output
  function put(t, k) {
    if (t == "") return
    if (np > 0 && kd[np] == k && pl[np] == pid[d] && own[np] == qn[d] && length(pc[np]) < 400) { pc[np] = pc[np] t; return }
    np++; pc[np] = t; kd[np] = k; pl[np] = pid[d]; own[np] = qn[d]
  }
  # lit <text> : text inside a quoted string
  function lit(t) { put(t, cm[d] ? 1 : qk[d]); if (qk[d] == 0) st[d] = st[d] word(t); if (qk[d] == 2) qt[d] = qt[d] t }
  function word(t) { gsub(/[ \t;&|<>()]/, "_", t); return t }
  # raw <text> : text outside quotes
  function raw(t) { put(t, 0); st[d] = st[d] t; if (d == 0) all = all t }
  # hole <text> : text outside quotes that stands for something else (a substitution, \x)
  function hole(t) { put(t, 0); st[d] = st[d] "_"; if (d == 0) all = all "_" }
  # A stage of a pipeline ends. What it was given to print or search for reaches the stages after
  # it, so each of those has to be a filter, and nothing may be written but to a document.
  function stage(   s, p) {
    p = pid[d]; s = st[d]; st[d] = ""
    if (has[p] == 2 && (s !~ /^[ \t]*(head|tail|wc|grep|egrep|fgrep|rg|sort|uniq|cut|tr|column|less|more|cat)([ \t]|$)/ || s ~ /^[ \t]*uniq.*[ \t][^- \t]/)) bad[p] = 1
    if (s ~ /[ \t](--output|-[A-Za-z]*o)/) bad[p] = 1
    gsub(/[0-9]?>&[ \t]*[12]([ \t]|$)/, " ", s); gsub(/(&|[0-9])?>>?[ \t]*\/dev\/(null|stderr|stdout|tty)([ \t]|$)/, " ", s)
    if (gsub(/>>?[ \t]*[^ \t<>]+\.(md|mdx|rst|adoc)([ \t]|$)/, " ", s)) doc[p] = 1
    if (s ~ />/) { bad[p] = 1; other = 1 }
    if (has[p]) has[p] = 2
    # A document stays text only while everything beside it is one of these.
    s = cut(s); sub(/^[)}][ \t]*/, "", s)
    if (d == 0 && s != "" && s !~ /^(cat|echo|printf|ls|wc|head|tail|grep|rg|cd|mkdir|true|test|\[|exit|then|else|fi|git[ \t]+(add|commit|status|diff|log|show|push|fetch|pull|branch|switch|checkout|stash|tag)|gh[ \t]+(pr|issue|release))([ \t]|$)/) other = 1
    if (d > 0 && !(tk[d] == 1 && s ~ /^cat[ \t]*<<_[ \t]*$/) && s != "") other = 1
  }
  function newpipe() { stage(); pid[d] = ++pids; on[d] = 0 }
  function push(t, k) { d++; q[d] = 0; st[d] = ""; pid[d] = ++pids; par[d] = 0; ty[d] = t; tk[d] = k; qk[d] = 0; qn[d] = 0; cm[d] = 0; br[d] = 0; on[d] = 0; tt[d] = 0 }
  function odd(s,   n) { n = 0; while (substr(s, length(s) - n, 1) == "\\" && n < length(s)) n++; return n % 2 }
  function opens(k, t) { q[d] = k; qn[d] = ++qns; qt[d] = ""; qk[d] = kindof(st[d]); put(t, 0); if (qk[d] == 2) has[pid[d]] = has[pid[d]] ? has[pid[d]] : 1 }
  function closes(t) {
    # A file name given to a search is no pattern.
    if (qk[d] == 2 && qt[d] ~ /(^|[\/=*])\.env([.*][^ \t]*)?$/) keep[qn[d]] = 1
    if (qk[d]) st[d] = st[d] ((qk[d] == 2 && qt[d] ~ /^-/) ? word(qt[d]) : "_")
    if (d == 0) all = all "_"
    q[d] = 0; cm[d] = 0; qk[d] = 0; qn[d] = 0; put(t, 0)
  }
  # comment <line> : does the line hold nothing but a comment (shell, Python, JS, SQL)? Not when a
  # quote in it may close a string from an earlier line, with a command after it.
  function comment(s) { return s !~ /["\047`].*[;&|`$(]/ && s ~ /^[ \t]*(#([^!]|$)|\/\/([ \t]|$)|-- )/ && s !~ /^[ \t]*#[ \t]*(define|pragma)[ \t]/ }
  # body <heredoc line> : a line of a heredoc, without what is certainly text in it
  function body(s,   e, p) {
    e = s; gsub(/\\\\/, "", e); gsub(/\\[`$]/, "", e)
    if (!hdq && e ~ /\$\(|`/) hdraw = 1
    if (hdraw) { put(s "\n", 0); return }
    if (hdtext) { put(s, 1); put("\n", 0); return }
    if (hdcont) { hdcont = odd(s); put(s "\n", 0); return }
    hdcont = odd(s)
    if (comment(s)) { put(s, 1); put("\n", 0); hdcont = 0; return }
    if (match(s, /^[^"\047`#{]*[^"\047`#{ \t][ \t]+# /) && comment(substr(s, RLENGTH - 1))) { p = RLENGTH - 2; put(substr(s, 1, p), 0); put(substr(s, p + 1), 1); put("\n", 0); hdcont = 0; return }
    put(s "\n", 0)
  }
  # The end of a line ends the command, unless it ends in a pipe.
  function eol() { put("\n", 0); if (on[d] && st[d] ~ /^[ \t]*$/) { st[d] = ""; return } newpipe(); if (d == 0) all = all ";" }
  { L[NR] = $0 }
  END {
    d = -1; push("", 0); prev = ""; nhd = 0; hd = ""; cont = 0
    for (n = 1; n <= NR && !fail; n++) {
      line = L[n]; len = length(line)
      if (hd != "") {
        t = line; if (hdtab) sub(/^\t+/, "", t)
        if (t == hd) { hd = ""; put(line, 0); eol() } else if (d > 0 && substr(t, 1, length(hd)) == hd && substr(t, length(hd) + 1) ~ /^[^A-Za-z0-9_]/) fail = 1; else body(line)
        continue
      }
      if (!cont) { prev = ""; tt[d] = 0 }
      # "$_" is the last word of the command before it, whatever that was.
      if (line ~ /\$\{?_([^A-Za-z0-9_]|$)/ || line ~ /(^|[^\\])\$\\$/) fail = 1
      if (q[d] != 0 && !odd(n > 1 ? L[n - 1] : "") && comment(line)) cm[d] = 1
      cont = 0; i = 1
      while (i <= len && !fail) {
        ch = substr(line, i, 1); nx = substr(line, i + 1, 1)
        if (q[d] == 0) {
          if (ch == "\\") { if (i == len) { cont = 1; put(ch, 0); st[d] = st[d] " "; if (d == 0) all = all " "; i++; continue } hole(ch nx); prev = "_"; i += 2; continue }
          if (ch == "\"") { opens(1, ch); prev = ch; i++; continue }
          if (ch == "$" && nx == "\047") { opens(3, "$\047"); prev = ch; i += 2; continue }
          if (ch == "\047") { opens(2, ch); prev = ch; i++; continue }
          if (ch == "#" && br[d] == 0 && !tt[d] && (prev == "" || index(" \t;&|", prev) > 0)) { if (ty[d] == "b") { fail = 1; break } put(substr(line, i), 1); i = len + 1; continue }
          # What is inside [[ ]] is a pattern or a word, never a comment.
          if (ch == "[" && nx == "[" && (prev == "" || index(" \t;&|(!", prev) > 0)) tt[d] = 1
          if (ch == "]" && nx == "]") tt[d] = 0
          if (ch == "$" && nx == "$") { raw("$$"); prev = "$"; i += 2; continue }
          # $(( )) that is plainly arithmetic; anything else that starts so may be a subshell.
          if (ch == "$" && nx == "(" && substr(line, i + 2, 1) == "(") { if (match(substr(line, i), /^\$\(\([^()`"\047\\#<]*\)\)/)) { t = substr(line, i, RLENGTH); hole(t); prev = "_"; i += RLENGTH; continue } fail = 1; break }
          if (ch == "$" && nx == "{") { br[d]++; raw("${"); prev = "{"; i += 2; continue }
          if (ch == "}" && br[d] > 0) { br[d]--; raw(ch); prev = ch; i++; continue }
          if (ch == "$" && nx == "(" && substr(line, i + 2, 1) != "(") { hole("$("); push("p", 0); prev = "("; i += 2; continue }
          if (ch == "`") {
            if (ty[d] == "b") { stage(); put(ch, 0); d--; prev = "_" } else { hole(ch); push("b", 0); prev = "(" }
            i++; continue
          }
          if (ch == "(") {
            if (prev == "<" || prev == ">") { hole(ch); push("p", 0) } else { if (prev == "=") nogo = 1; par[d]++; raw(ch); newpipe() }
            prev = ch; i++; continue
          }
          if (ch == ")") {
            if (par[d] > 0) { par[d]--; newpipe(); raw(ch); st[d] = "" }
            else if (d > 0 && ty[d] == "p") { stage(); put(ch, 0); d-- }
            else { newpipe(); raw(ch); st[d] = "" }
            prev = ch; i++; continue
          }
          if (ch == "<" && nx == "<") {
            if (substr(line, i, 3) == "<<<") { raw("<<<"); prev = "<"; i += 3; continue }
            rest = substr(line, i + 2)
            if (hdnext != "" || !match(rest, /^-?[ \t]*("[A-Za-z0-9_.-]+"|\047[A-Za-z0-9_.-]+\047|\\?[A-Za-z0-9_.-]+)/)) { fail = 1; break }
            w = substr(rest, 1, RLENGTH); hdtab = (w ~ /^-/); hdq = (w ~ /["\047\\]/)
            hdl = i + 2 + RLENGTH; if (hdl <= len && index(" \t;&|<>()", substr(line, hdl, 1)) == 0) { fail = 1; break }
            hdpre = st[d]; sub(/^-?[ \t]*/, "", w); gsub(/["\047\\]/, "", w); hdnext = w; hdd = d; hdp = pid[d]
            raw("<<"); hole(substr(line, i + 2, hdl - i - 2)); prev = "_"; i = hdl; continue
          }
          if (ch == ";" || ch == "&" || ch == "|") {
            # >& and &> are redirects.
            if (ch == "&" && (prev == ">" || nx == ">")) { raw(ch); prev = ch; i++; continue }
            two = (nx == ch || (ch == "|" && nx == "&"))
            raw(two ? ch nx : ch); sub(/[;&|]+$/, "", st[d])
            if (ch == "|" && (nx != "|")) { stage(); on[d] = 1 } else newpipe()
            prev = ch; i += two ? 2 : 1; continue
          }
          # A run of plain characters.
          if (match(substr(line, i, 200), /^[A-Za-z0-9_.,:=%+@~\/-]+/)) { t = substr(line, i, RLENGTH); raw(t); if (t == "case" && d > 0) fail = 1; prev = substr(t, RLENGTH); i += RLENGTH; continue }
          raw(ch); prev = ch; i++; continue
        }
        if (q[d] == 1) {
          if (ch == "\\") { if (i == len) { cont = 1; put(ch, 0); i++; continue } lit(ch nx); i += 2; continue }
          if (ch == "\"") { closes(ch); prev = ch; i++; continue }
          if (ch == "$" && nx == "{") { if (match(substr(line, i), /^\$\{[^}"]*\}/) && substr(line, i, RLENGTH) !~ /\$\(|`/) { lit(substr(line, i, RLENGTH)); i += RLENGTH; continue } fail = 1; break }
          if (ch == "$" && nx == "(" && substr(line, i + 2, 1) == "(") { if (match(substr(line, i), /^\$\(\([^()`"\\]*\)\)/)) { lit(substr(line, i, RLENGTH)); i += RLENGTH; continue } fail = 1; break }
          if (ch == "$" && nx == "(") { put("$(", 0); push("p", qk[d]); prev = "("; i += 2; continue }
          if (ch == "`") { if (ty[d] == "b") { fail = 1; break } put(ch, 0); push("b", 0); prev = "("; i++; continue }
          if (match(substr(line, i, 400), /^[^\\"$`]+/)) { lit(substr(line, i, RLENGTH)); i += RLENGTH; continue }
          lit(ch); i++; continue
        }
        if (q[d] == 3 && ch == "\\") { lit(ch nx); i += 2; continue }
        if (ch == "\047") { closes(ch); prev = ch; i++; continue }
        if (match(substr(line, i, 400), q[d] == 3 ? "^[^\\\\\047]+" : "^[^\047]+")) { lit(substr(line, i, RLENGTH)); i += RLENGTH; continue }
        lit(ch); i++
      }
      if (fail) break
      # The end of the line.
      if (q[d] != 0) { if (cont) { cm[d] = 0; put("\n", 0) } else { if (cm[d]) { cm[d] = 0; put("\n", 0) } else lit("\n") } }
      else if (cont) put("\n", 0)
      else {
        if (hdnext != "") {
          hd = hdnext; hdnext = ""; hdraw = 0; hdcont = 0; hdtext = 0
          if (d != hdd) { fail = 1; break }
          s = cut(hdpre)
          if (d > 0 && tk[d] == 1 && s ~ /^cat[ \t]*$/ && st[d] ~ /^[ \t]*cat[ \t]*<<_[ \t]*$/) hdtext = 1
          if (s ~ /^git([ \t]+(-[Cc][ \t]+[^ \t]+|-[^-Cc \t][^ \t]*|--[^ \t]+))*[ \t]+(commit|tag|notes)[ \t]/ && s ~ /[ \t](-F[ \t]*|--file(=|[ \t]+))(-|\/dev\/stdin)[ \t]*$/) hdtext = 1
          if (s ~ /^gh([ \t]+(-R|--repo)[ \t]+[^ \t]+)*[ \t]+(pr|issue|release)[ \t]+(create|new|comment|edit|review)[ \t]/ && s ~ /[ \t](-F[ \t]*|--(body|notes)-file(=|[ \t]+))-[ \t]*$/) hdtext = 1
          s = cut(st[d])
          if (d == 0 && pid[d] == hdp && !on[d] && s ~ /^cat[ \t]/ && gsub(/<<_/, " ", s) == 1 && gsub(/>>?[ \t]*[^ \t<>]+\.(md|mdx|rst|adoc)([ \t]|$)/, " ", s) == 1 && s ~ /^cat[ \t]*$/) { hdtext = 1; hddoc = 1 }
          put("\n", 0); continue
        }
        eol()
      }
    }
    if (fail || cont || hd != "" || hdnext != "" || d != 0 || q[0] != 0) exit 3
    stage()
    # What is printed inside a group, loop or function goes where the whole of it goes.
    if (all ~ /(^|[ \t;&|)])(\}|done|fi|esac)[ \t]*[0-9&]*(>|<|\|([^|]|$))/ || all ~ /\)[ \t]*[0-9&]*(>|<|\|([^|]|$))/ || all ~ /\([ \t]*\)/ || all ~ /(^|[ \t;&|(])(function|coproc|exec)[ \t>]/) nogo = 1
    if (other && hddoc) exit 3
    for (k = 1; k <= np; k++) {
      x = (kd[k] == 1 || (kd[k] == 2 && !nogo && !bad[pl[k]] && !(other && doc[pl[k]]) && !keep[own[k]]))
      if (!x) { printf "%s", pc[k]; was = 0 } else if (!was) { printf "_"; was = 1 }
    }
  }'; }
seen="$cmd"
case "$cmd" in *\"*|*\'*|*'#'*|*'<<'*)
  case "$cmd" in *reset*|*clean*|*checkout*|*rm[[:space:]]*|*push*|*curl*|*wget*|*sudo*|*publish*|*release*|*submit*|*update*|*DROP*|*TRUNCATE*|*.env*)
    s="$(blank)" && [ -n "$s" ] && seen="$s" ;;
  esac ;;
esac
join "$seen"
c=" $(printf '%s' "$flat" | tr '\n' ' ' | strip | spread) "
cl=" $(printf '%s' "$flat" | strip | spread | tr '\n' ';') "
# parse [1] : the parsed view of the command; 1 is the .env rule's, and reads seen.
parse() { local text="$cmd"; [ -z "${1:-}" ] || text="$seen"; printf '%s\n' "$text" | dirq | awk -v rd="${1:-0}" '
  # talk: the statement being read only carries text (a commit message, the body of a PR), so a
  # heredoc in it, given to it or to the cat in its substitution, is prose.
  function talk(   s) {
    s = b[0]; sub(/^.*[;&|]/, "", s)
    if (s !~ /^[ \t]*(git[ \t]+([^ \t]+[ \t]+)*(commit|tag|notes)|gh)[ \t]/) return 0
    return d == 0 || b[d] ~ /^[ \t]*cat[ \t]*<<[^|]*$/
  }
  # code <heredoc line> : the line without a comment on it (shell, Python, JS). What follows a
  # separator is kept, so nothing hides behind a # that was not a comment.
  # (A * line is one only before a word: the stars of a crontab line are its times.)
  function code(s,   p, t) {
    if (match(s, /^([^"\047`]*[ \t])?(#|\/\/)/)) { p = RLENGTH; if (substr(s, p, 1) == "/") p--; t = substr(s, p); sub(/^(#|\/\/)[^;&|`$]*/, " ", t); s = substr(s, 1, p - 1) t }
    sub(/^[ \t]*\*[ \t]+[A-Za-z][^;&|`$]*/, " ", s); return s
  }
  # odd <line> : does it end in a backslash that joins it to the next?
  function odd(s,   n) { n = 0; while (n < length(s) && substr(s, length(s) - n, 1) == "\\") n++; return n % 2 }
  function emit(s) { if (s ~ /[^ \t;]/) print s }
  function push(t) { b[d] = b[d] SP; d++; q[d] = 0; b[d] = ""; pc[d] = 0; ty[d] = t }
  # subs <heredoc line> : what is inside each $( ) and each pair of backticks, kept in extra[]
  function subs(s,   i, n, dep, st, c, r) {
    n = length(s)
    for (i = 1; i <= n; i++) {
      c = substr(s, i, 1)
      if (c == "$" && substr(s, i + 1, 1) == "(") {
        st = i + 2; dep = 1
        for (i = st; i <= n && dep > 0; i++) { c = substr(s, i, 1); if (c == "(") dep++; else if (c == ")") dep-- }
        if (dep != 0) hdsub = 1
        extra[++ne] = (dep == 0) ? substr(s, st, i - 1 - st) : substr(s, st); i--
      } else if (c == "`") {
        st = i + 1; r = index(substr(s, st), "`")
        if (r == 0) { hdsub = 1; extra[++ne] = substr(s, st); return }
        extra[++ne] = substr(s, st, r - 1); i = st + r - 1
      }
    }
  }
  # place <command text> <where its << was read> <heredoc body> : the text with the body given
  # to the command that reads it and, through a pipe, to each command after it in that pipeline
  # (cat <<EOF | bash). It stops at ; && || and a lone &: what follows those does not read it.
  function place(buf, pos, body,   pre, rest, o, i, n, c, nx, pv, done) {
    if (body == "") return buf
    pre = substr(buf, 1, pos); rest = substr(buf, pos + 1); o = ""; n = length(rest); done = 0
    for (i = 1; i <= n; i++) {
      c = substr(rest, i, 1); nx = substr(rest, i + 1, 1); pv = (i > 1) ? substr(rest, i - 1, 1) : ""
      if (!done) {
        if (c == "|" && nx != "|" && pv != "|") o = o " " body " "
        else if (c == ";" || (c == "|" && nx == "|") || (c == "&" && pv != ">" && pv != "<" && pv != "|" && nx != ">")) { o = o " " body " "; done = 1 }
      }
      o = o c
    }
    if (!done) o = o " " body
    return pre o
  }
  { L[NR] = $0 }
  END {
    # d: how deep in command substitutions. Per level: q quote state (0 none, 1 double, 2
    # single, 3 the $-single kind, where a backslash escapes), b the command text so far, pc
    # open plain parentheses, ty what opened the level. cont: the line before ended in a
    # backslash, so this one continues it.
    SP = rd ? "\002" : " "; SEP = rd ? "\003" : " "
    d = 0; q[0] = 0; b[0] = ""; pc[0] = 0; ty[0] = ""; cont = 0
    hd = ""; hdq = 0; hdnext = ""; start = 1; hdstart = 1; hdpos = 0; hdd = 0; hdbuf = ""; hdsub = 0
    for (n = 1; n <= NR; n++) {
      line = L[n]
      if (hd != "") {
        t = line; gsub(/^[ \t]+|[ \t]+$/, "", t)
        if (t == hd) { if (hdline != "") extra[++ne] = code(hdline); hdline = ""; b[d] = place(b[d], hdpos, hdbuf); hd = ""; hdbuf = ""; hdsub = 0; continue }
        # A heredoc body is text of the command it is given to, and stays whole: if that command
        # is a shell, the whole body is judged with it. Where the delimiter is not quoted the
        # shell also runs the substitutions in the body, so each of those is judged as a
        # command of its own (and every line of one that runs over several lines).
        if (rd && !hdtalk) {
          if (odd(line)) { hdline = hdline substr(line, 1, length(line) - 1) " "; continue }
          s = code(hdline line); hdline = ""
          # A test being written to a file may load the settings for tests; nothing is read now.
          if (hdfile && s ~ /(open|read[A-Za-z_]*)\(/) gsub(/\.env\.(test|testing|ci)["\047]/, "test_settings", s)
          extra[++ne] = s; continue
        }
        if (!hdq) { if (hdsub) extra[++ne] = line; else if (line ~ /\$\(|`/) subs(line) }
        if (rd) continue
        gsub(/[;&|]/, " ", line); gsub(/\$\(|`/, " ", line)
        hdbuf = hdbuf " " line; continue
      }
      if (cont) { cont = 0; b[d] = b[d] " " }
      else if (d == 0 && q[0] == 0) { emit(b[0]); b[0] = ""; start = n }
      else if (q[d] == 0) b[d] = b[d] ";"
      else b[d] = b[d] ((rd && odd(L[n - 1])) ? SP : SEP)
      len = length(line)
      for (i = 1; i <= len; i++) {
        ch = substr(line, i, 1)
        if (q[d] == 0) {
          if (ch == "\\") { if (i == len) { cont = 1; continue } b[d] = b[d] ch substr(line, i + 1, 1); i++; continue }
          if (rd && (ch == "\"" || ch == "\047") && substr(line, i + 1, 1) == ch) { b[d] = b[d] SP; i++; continue }
          if (ch == "\"") { q[d] = 1; continue }
          if (ch == "$" && substr(line, i + 1, 1) == "\047") { q[d] = 3; i++; continue }
          if (ch == "\047") { q[d] = 2; continue }
          if (ch == "#" && (i == 1 || index(" \t;&|(", substr(line, i - 1, 1)) > 0)) { b[d] = b[d] ";" substr(line, i); break }
          if (ch == "$" && substr(line, i + 1, 1) == "(") {
            if (substr(line, i + 2, 1) == "(") { b[d] = b[d] "$(("; pc[d] += 2; i += 2; continue }
            push("p"); i++; continue
          }
          if (ch == "`") { if (ty[d] == "b") { emit(b[d]); d-- } else push("b"); continue }
          # <( ) runs a command of its own.
          if (ch == "(") { pc[d]++; b[d] = b[d] ((rd && i > 1 && index("<>", substr(line, i - 1, 1)) > 0) ? ";" : ch); continue }
          if (ch == ")") {
            if (pc[d] > 0) { pc[d]--; b[d] = b[d] ch; continue }
            if (d > 0 && ty[d] == "p") { emit(b[d]); d--; continue }
            # A ) that closes nothing ends a case pattern: what follows is a command.
            b[d] = b[d] ";"; continue
          }
          if (ch == "<" && substr(line, i, 3) == "<<<") { b[d] = b[d] "<<<"; i += 2; continue }
          if (ch == "<" && substr(line, i, 2) == "<<" && hdnext == "") {
            rest = substr(line, i + 2)
            if (match(rest, /^-?[ \t]*["\047\\]?[A-Za-z0-9_.-]+/)) {
              w = substr(rest, 1, RLENGTH); hdq = (w ~ /["\047\\]/) ? 1 : 0
              sub(/^-?[ \t]*["\047\\]?/, "", w); hdnext = w; hdpos = length(b[d]); hdd = d
            }
          }
          b[d] = b[d] ch
        } else if (q[d] == 1) {
          if (ch == "\\") { if (i == len) { cont = 1; continue } b[d] = b[d] ((rd && substr(line, i + 1, 1) == "n") ? SEP : " "); i++; continue }
          if (ch == "\"") { q[d] = 0; continue }
          if (ch == "$" && substr(line, i + 1, 1) == "(" && substr(line, i + 2, 1) != "(") { push("p"); i++; continue }
          if (ch == "`") { push("b"); continue }
          if (ch == ";" || ch == "&" || ch == "|") { b[d] = b[d] SEP; continue }
          b[d] = b[d] (ch == " " ? SP : ch)
        } else {
          if (rd && ch == "\\" && substr(line, i + 1, 1) == "n") { b[d] = b[d] SEP; i++; continue }
          if (q[d] == 3 && ch == "\\") { b[d] = b[d] " "; i++; continue }
          if (ch == "\047") { q[d] = 0; continue }
          if (ch == ";" || ch == "&" || ch == "|" || ch == "`") { b[d] = b[d] SEP; continue }
          if (ch == "$" && substr(line, i + 1, 1) == "(") { b[d] = b[d] SEP; continue }
          b[d] = b[d] (ch == " " ? SP : ch)
        }
      }
      # The body starts after the whole line, continuation lines included.
      if (hdnext != "" && !cont) {
        if (q[d] == 0) { hd = hdnext; hdstart = n; hdtalk = talk(); hdfile = (d == 0 && b[0] ~ /^[ \t]*cat[ \t][^;&|]*$/ && b[0] ~ />/); hdbuf = ""; if (d != hdd || hdpos > length(b[d])) hdpos = length(b[d]) }
        hdnext = ""
      }
    }
    if (hd != "") b[d] = place(b[d], hdpos, hdbuf)
    open = (hd != "" || d > 0 || q[0] != 0)
    for (; d >= 0; d--) emit(b[d])
    for (j = 1; j <= ne; j++) print extra[j]
    if (open) { k = (hd != "") ? hdstart : start; for (j = k + 1; j <= NR; j++) print L[j] }
  }' | tr -d "\"'" | spread; }
clj=" $(parse | tr '\n' ';') "

# grep exits 0 on a match and 1 on none; anything else means the rule could not be evaluated, and
# a rule that cannot be evaluated blocks.
# has_re <text> <regex>
has_re() {
  # grep's own status: with pipefail, grep leaving at the first match of a long text is a failed printf.
  printf '%s' "$1" | grep -Eq -- "$2"
  local rc=${PIPESTATUS[1]}
  [ "$rc" -le 1 ] || block "the guard could not evaluate one of its rules (grep exited $rc), so it cannot say this is safe"
  return "$rc"
}
m() { has_re "$c" "$1"; }

# git or gh with options before the subcommand: git -C ../wt push, git -c k=v push,
# git --no-pager push, gh -R o/r pr merge, gh pr --repo o/r ready. An option may take one value.
OPT='([[:space:]]+-[^[:space:];&|]+([[:space:]]+[^-[:space:];&|][^[:space:];&|]*)?)*'
GIT="git${OPT}[[:space:]]+"
GHPR="gh${OPT}[[:space:]]+pr${OPT}[[:space:]]+"

# Commands that only carry text: what they are given is a message, a pattern or a file's content.
TEXTCMD="${GIT}(commit|log|grep|show|diff|tag|notes|blame|add|status|branch)|grep|egrep|fgrep|rg|ag|echo|printf|cat|sed|awk|jq|head|tail|wc|ls|tee"
# lead <segment> : the segment without leading assignments, shell keywords and wrappers, so its
# first word is the command. Nothing is cut from its end: a # further on may be inside text that
# was joined from a quote, with a command on the line after it.
lead() {
  printf '%s' "$1" | sed -E -e 's/^[[:space:]]+//' -e ':a' \
    -e 's/^([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+|(then|do|else|elif|if|while|until|!|time|command|builtin|exec|env|nohup|nice|xargs|timeout[[:space:]]+[^[:space:]]+)[[:space:]]+|[({][[:space:]]*)//' -e 'ta'
}
# segments <view> : one command per line (split at ; & | $( and backticks)
segments() { printf '%s' "$1" | sed -e 's/\$(/;/g' -e 's/`/;/g' | tr ';&|' '\n\n\n'; }

# Deletes and pushes, one command at a time. A search (grep, rg, git grep, git log) is skipped:
# what it looks for is not a command.
prot="${HARNESS_PROTECTED_BRANCHES:-main master production release}"
while IFS= read -r seg; do
  # rm as a word (after a parenthesis or a path too), or a git push. Tested without starting a
  # process: a long file being written has many lines that only contain "rm" or "push".
  seg=" ${seg//(/ } "; seg="${seg//\/rm / rm }"
  case "$seg" in *" rm "*|*git*push*) ;; *) continue ;; esac
  # (Not when a ) follows the word: that is a case label, and a command comes after it.)
  has_re " $(lead "$seg")" "^ (${GIT}(grep|log)|grep|egrep|fgrep|rg|ag)([[:space:]]+[^)[:space:]]|[[:space:]]*$)" && continue
  # Recursive delete aimed at root, home, parent, or current dirs, or a bare wildcard, with or
  # without a trailing /*: rm -rf ~/*, $HOME, ${HOME}/*, ../*, ./*, ., /, *. Only rm's own
  # arguments count, so `find . -exec rm -rf {} +` is not judged by find's dot.
  # `git rm --cached` only takes files out of the index. Without --cached it deletes them, with
  # any uncommitted change in them, so it is judged like rm.
  case "$seg" in *" rm "*)
    rp=" ${seg#* rm }"
    if ! { has_re "$seg" "[[:space:]]${GIT}rm[[:space:]]" && has_re "$seg" '[[:space:]]--cached([[:space:]]|$)'; } && has_re "$rp" '[[:space:]](-[^[:space:]-]*[rR][^[:space:]]*|--recursive)([[:space:]]|$)' \
       && has_re "$rp" '[[:space:]]((~|\$HOME|\$\{HOME\}|\.\.|\.)(/\*?)?|/\*?|\*)([[:space:]]|$)'; then
      block "recursive delete of root/home/parent/current dir or a wildcard"
    fi ;;
  esac
  # Pushes.
  case "$seg" in *push*) ;; *) continue ;; esac
  p="$(printf '%s' "$seg" | grep -Eo -- "${GIT}push([[:space:]].*)?$" | head -n 1)"
  [ -n "$p" ] || continue
  p=" $p "
  ms() { has_re "$p" "$1"; }
  if ms '(--force([[:space:]=]|$)|[[:space:]]-[a-zA-Z]*f[a-zA-Z]*([[:space:]]|$)|[[:space:]]\+[^[:space:]]+)'; then
    if is_strict; then block "force push in $(harness_mode) mode"; fi
    block "force push (use --force-with-lease on your own feature branch if you must)"
  fi
  is_strict && ms '[[:space:]](--mirror|--all)([[:space:]]|$)' && block "pushing every branch (--mirror, --all) in $(harness_mode) mode"
  # The branch that a bare push would send: the one checked out where the push runs.
  dir="$(printf '%s' "$p" | sed -nE 's/^.*[[:space:]]-C[[:space:]]+([^[:space:]]+).*$/\1/p')"
  [ "$dir" = QUOTED_DIR ] && dir="$(printf '%s' "$flat" | sed -nE -e 's/^.*-C[[:space:]]+"([^"]*)".*$/\1/p' -e "s/^.*-C[[:space:]]+'([^']*)'.*\$/\\1/p" | head -n 1)"
  cur="$(cd "$root" 2>/dev/null && git ${dir:+-C "$dir"} branch --show-current 2>/dev/null)"
  for b in $prot; do
    if ms "([[:space:]:]|refs/heads/)${b}([[:space:]]|$)"; then
      if ms '--force-with-lease' || is_strict; then block "push to protected branch '$b'"; fi
    fi
    if [ "$cur" = "$b" ] && is_strict; then block "pushing while on protected branch '$b' in $(harness_mode) mode"; fi
  done
done <<SEGS1
$(segments "$cl")
SEGS1
# The branch is read before the command runs, so a command that first switches to a protected
# branch and then pushes would be judged by the branch it started on. Walk the commands in
# order and remember where the last checkout or switch lands.
if is_strict; then
  sw=""
  while IFS= read -r seg; do
    case "$seg" in *git*checkout*|*git*switch*|*git*push*) ;; *) continue ;; esac
    # A trailing comment is cut, and a command that only carries text (a commit message, a note,
    # a search) is passed over: naming a checkout is not doing one.
    seg=" $seg "; seg="${seg%% \#*} "
    has_re " $(lead "$seg")" "^ (${TEXTCMD})([[:space:]]+[^)[:space:]]|[[:space:]]*$)" && continue
    # `git checkout <ref> -- <path>` takes files, not a branch.
    if has_re "$seg" "[[:space:]/]${GIT}(checkout|switch)[[:space:]]" && ! has_re "$seg" '[[:space:]]--[[:space:]]+[^[:space:]]'; then
      # Where it lands: the first word that is no option (after -b or -c that is the new branch).
      t="$(printf '%s' "$seg" | sed -E -e 's/^.*[[:space:]](checkout|switch)[[:space:]]+//' -e 's/^(-[^[:space:]]+[[:space:]]+)*//' -e 's/[[:space:]].*$//')"
      sw=""; for b in $prot; do [ "$t" = "$b" ] && sw="$b"; done
    fi
    [ -n "$sw" ] && has_re "$seg" "[[:space:]/]${GIT}push([[:space:]]|$)" \
      && block "switching to protected branch '$sw' and pushing in one command in $(harness_mode) mode"
  done <<SEGS2
$(segments "$cl")
SEGS2
fi

# Discarding uncommitted work
m "${GIT}reset[[:space:]][^;&|]*--hard" && block "git reset --hard discards uncommitted work"
m "${GIT}clean[[:space:]]([^;&|]*[[:space:]])?(-[a-zA-Z]*f[a-zA-Z]*|--force)([[:space:];&|]|$)" && block "git clean -f deletes untracked files"
m "${GIT}checkout[[:space:]]+(--[[:space:]]+)?\.([[:space:];&|]|$)" && block "git checkout . discards uncommitted work"

# Remote code execution
m '(curl|wget)[^|]*\|[[:space:]]*(sudo[[:space:]]+)?(ba|z)?sh([[:space:];&|]|$)' && block "piping a download straight into a shell"

# Reading secrets through the shell (the file guard covers Read/Edit/Write/Grep).
# Judged one command at a time, on what the command does with the file: naming .env in a comment,
# a commit message, a search pattern or a .gitignore is not reading it. `.env` must start a path
# segment, so `process.env.X` doesn't count. Example files are fine, so their names are dropped
# before judging (not the whole command exempted). Prints the first command that reads one.
#   A reader (cat, head...) reads any file it is given. Behind another command (docker exec, sudo)
#   or inside a quoted script the word may be prose, so there it stops at an article or the like.
#   A search (grep, rg) reads its files, not its pattern: the first word that is no option.
#   source and . read the word after them. A script's open() and read...() read their argument,
#   unless they open it to write.
#   A file found by name (find -name .env, git ls-files | grep .env) is read when what was found
#   goes to a reader: through xargs, -exec, a while loop, a substitution or a variable.
env_reads() {
  showone() { printf '%s' "$one" | tr -s ' ;' | sed 's/^[ ;]*//'; }
  local text="${GIT}(commit|tag|notes)|sed|ls" v one found rd rdx arg got name
  v="$(parse 1 | sed -E 's/\.env\.(example|sample|template)//g')"
  [ -n "$v" ] || return 2
  # Lines kept apart as ; and a line that ends in a pipe joined to the next. 2>&1 is no separator,
  # and a path that is left out is not looked for.
  one="$(printf '%s' "$cl" | sed -E -e 's/\.env\.(example|sample|template)//g' -e 's/\|[[:space:];]*;/| /g' -e 's/[0-9]? ?> ?&[0-9]?//g' \
    -e 's/(!|-not)[[:space:]]+-[a-z]+[[:space:]]+[^[:space:]]+//g' -e 's/--exclude(-dir)?[=[:space:]][^[:space:]]+//g')"
  rd='(source|\.|([^[:space:];&|]*[/\\])?([a-z]*cat|less|more|g?head|g?tail|bat|[a-z]*grep|rg))[[:space:]]'
  rdx='(source|\.|([^[:space:];&|]*[/\\])?([a-z]*cat|less|more|g?head|g?tail|bat|[a-z]*grep|rg|sed|[gmn]?awk|cut|tac|nl|sort|strings|base64|xxd|od))[[:space:]]'
  found='(find|fd|fdfind|ls|ls-files|[a-z]*grep|rg)[[:space:]](([^;&|]*[[:space:]/=])?\.env([.*[:space:]]|$)|[^;&|]*\*\.env([*[:space:]]|$))'
  arg='[^;&|]*(\{\}|\$)'
  for got in "[[:space:]]${found}[^;&]*\|([^;&]*[[:space:]])?(xargs|parallel)[[:space:]](([^;&|]*[[:space:]])?${rdx}|.*[[:space:]]${rdx}${arg})" \
    "[[:space:]]${found}.*\|[[:space:]]*while[[:space:]].*[[:space:]]${rdx}[^;&|]*\\$" \
    "[[:space:]]${found}(.*[[:space:]])?(-exec|-execdir|-ok|-okdir|-x|-X)[[:space:]](([^;&|]*[[:space:]])?${rdx}|.*[[:space:]]${rdx}${arg})" \
    "[[:space:]]${rdx}[^;&|]*(\\$\(|\`|<[[:space:]]?\()[^;&)]*[[:space:]]${found}" \
    "[[:space:]]${rdx}[^;&|]*\\$.*<[[:space:]]?\([^;&)]*[[:space:]]${found}" \
    "<[[:space:]]?\([^;&)]*[[:space:]]${found}.*[[:space:]]${rdx}[^;&|]*\\$"; do
    has_re "$one" "$got" && { showone; return 0; }
  done
  # A variable set, or a loop fed, from what was found.
  for name in $(printf '%s' "$one" | grep -Eo "([A-Za-z_][A-Za-z0-9_]*=|for [A-Za-z_][A-Za-z0-9_]* in )(\\$\(|\`)([^;&)]*[[:space:]])?${found}" \
      | sed -E -e 's/^for ([A-Za-z0-9_]+) in .*$/\1/' -e 's/^([A-Za-z0-9_]+)=.*$/\1/' | sort -u); do
    has_re "$one" "[[:space:]]${rdx}[^;&|]*\\$\{?${name}" && { showone; return 0; }
  done
  # (A command put in a variable is kept: CMD="cat .env".)
  lead "$(segments "$v" | sed -E "s/^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*"$'\002'")/set \\1/")" \
    | grep -F .env | grep -Ev "^(#|(${text})([[:space:]]|\$))" | awk '
    function env(w) { return w ~ /(^|[\/=])\.env([.*?\r]|$)/ }
    # reads <words> <how many> <at> <is it the command itself> : does the word there read a .env?
    function reads(w, n, i, direct,   c, j, x, pat) {
      c = w[i]; sub(/^[^ ]*[=:{(,]/, "", c); sub(/^.*[\/\\]/, "", c); sub(/^[@-]+/, "", c)
      if (c == "." || c == "source") return env(w[i + 1]) || (w[i + 1] == "--" && env(w[i + 2]))
      if (c ~ /^([a-z]*cat|less|more|g?head|g?tail|bat)$/) {
        for (j = i + 1; j <= n; j++) {
          if (env(w[j])) return 1
          if (!direct && w[j] ~ /^(an?|the|this|that|any|your|my|our|its|and|or|of|in|on|to|from|for|into|with|is|are)$/) return 0
        }
        return 0
      }
      if (c !~ /^([a-z]*grep|rg|jq)$/) return 0
      pat = 0
      for (j = i + 1; j <= n; j++) {
        x = w[j]
        if (x ~ /^[<>]$/) { if (env(w[j + 1])) return 1; if (w[j + 1] !~ /^[<>]$/) j++; continue }
        if (x ~ /^(-e|--regexp)$/) { pat = 1; j++; continue }
        if (x ~ /^(-e|--regexp=)/) { pat = 1; continue }
        if (x ~ /^(-f|--file)$/) { pat = 1; continue }
        if (c == "jq" && x ~ /^--(arg|argjson)$/) { j += 2; continue }
        if (x ~ /^--exclude/) { if (x !~ /=/) j++; continue }
        if (x ~ /^(-g|--glob|--iglob|--include)$/ || (c == "rg" && x ~ /^(-t|--type)$/)) { if (env(w[++j])) return 1; continue }
        if (x ~ /^(-[A-Za-z]*[ABCm]|--(after-|before-)?context|--max-count)$/ && w[j + 1] ~ /^[0-9]+$/) { j++; continue }
        if (x ~ /^-/) { if (env(x)) return 1; continue }
        if (!pat) { pat = 1; continue }
        if (env(x)) return 1
      }
      return 0
    }
    function hit(s) { gsub(/[\002\003]/, " ", s); print s; exit }
    {
      s = $0; gsub(/[\002\003]/, " ", s)
      t = s; gsub(/\.env[^ ,]*[ )]*, *(mode=)?[wax][bt+]* *[,)]/, " ", t); gsub(/\.env[^ ]* \) ?\.open\( *[wax]/, " ", t)
      if (t ~ /(^|[^A-Za-z_])(open|read[A-Za-z_]*)\( ([^)]*[ \/=])?\.env([., ]|$)/ || t ~ /\.env[^ ]* \) ?\.(open|read)/) hit($0)
      n = split($0, w, " ")
      if (reads(w, n, 1, 1)) hit($0)
      if (w[1] ~ /^[gmn]?awk$/ && $0 !~ /system\(|getline/) next
      # The arguments of a reader or a search are files and patterns; anything else may run them.
      c = w[1]; sub(/^.*\//, "", c)
      if (c ~ /^([a-z]*cat|less|more|head|tail|bat|[a-z]*grep|rg|jq)$/) next
      for (i = 2; i <= n; i++) if (reads(w, n, i, 0)) hit($0)
      # A quoted script: each command in it, without its comments.
      for (i = 1; i <= n; i++) {
        if (w[i] !~ /[\002\003]/) continue
        np = split(w[i], part, "\003")
        for (k = 1; k <= np; k++) {
          gsub(/\002/, " ", part[k]); if (part[k] ~ /^ *#([^!]|$)/) continue
          nv = split(part[k], v, " ")
          for (j = 1; j <= nv; j++) if (reads(v, nv, j, 0)) hit($0)
        }
      }
    }'
}
case "$cmd" in *.env*)
  read_by="$(env_reads)"; rc=$?  # 1: no command left to judge (grep -v), anything more is a failure
  [ -z "$read_by" ] || block "reading .env secrets, in: $(printf '%s' "$read_by" | cut -c1-120)"
  [ "$rc" -le 1 ] || block "the guard could not evaluate its .env rule (exit $rc), so it cannot say this is safe" ;;
esac

# Tests written first (scripts/tests-first.sh): its folder is changed by that script only, and the
# hidden tests in it are not unpacked. Reading the report is fine, and so is writing about it. In
# parallel and auto modes the decisions that are the user's are refused here too, so that a mode set
# in front of the command changes nothing.
case "$cmd" in *tests-first*)
  while IFS= read -r seg; do
    case "$seg" in *tests-first*) ;; *) continue ;; esac
    s=" $(lead "$seg") "
    has_re "$s" "^ (${GIT}(commit|tag|notes|log|grep)|gh|#)([[:space:]]|$)" && continue
    if has_re "$s" '\.harness/tests-first|tests-first/[^[:space:]]*sealed'; then
      if has_re "$s" 'sealed' || has_re "$s" '>[[:space:]>|]*[^[:space:]]*\.harness/tests-first' || ! has_re "$s" '^ (cat|head|tail|less|ls|wc|jq|grep|rg|diff|test|\[|echo|printf)[[:space:]]'; then
        block ".harness/tests-first/ is changed only by .harness/bin/tests-first, and holds tests that stay hidden until the work is done"
      fi
    fi
    if is_strict && has_re "$s" 'tests-first(\.sh)?["'"'"']?([[:space:]]+--[a-z]+[[:space:]]+[^[:space:]]+)*[[:space:]]+["'"'"']?(approve|unlock|reveal|drop)(["'"'"'[:space:]]|$)' && ! has_re "$s" '^ (echo|printf|grep|rg|cat)[[:space:]]'; then
      block "approving, unlocking, revealing or dropping the tests written first in $(harness_mode) mode, where nobody is there to decide"
    fi
  done <<SEGS
$(segments "$clj")
SEGS
  ;;
esac

# Irreversible external actions: only allowed interactively
if is_strict; then
  m '[[:space:]]sudo[[:space:]]' && block "sudo in $(harness_mode) mode"
  m '(npm|pnpm|yarn|bun)[[:space:]]+(npm[[:space:]]+)?publish|cargo[[:space:]]+publish|eas[[:space:]]+(submit|update)|gh[[:space:]]+release[[:space:]]+create' \
    && block "publishing/releasing in $(harness_mode) mode"
  m '(DROP|TRUNCATE)[[:space:]]+(TABLE|DATABASE|SCHEMA)' && block "destructive SQL in $(harness_mode) mode"

  # Pull requests: an unattended run may open a draft and nothing more. The user reads the draft
  # and marks it ready. These rules read the quote-aware view one command at a time. A command
  # that only carries text, such as a commit message or a search pattern, is skipped, so
  # writing about `gh pr merge` is not running it. Everything
  # else is matched anywhere in the segment, so a wrapper in front (bash -c, npx) does not hide
  # it. This stops the spellings an agent actually writes; it is not a wall against someone
  # set on hiding a command (a script written to disk and run later is not read).
  mode="$(harness_mode)"
  while IFS= read -r seg; do
    # Most commands have nothing to do with pull requests; skip those before starting a process.
    case "$seg" in *gh*|*curl*|*graphql*) ;; *) continue ;; esac
    case "$seg" in *create*|*new*|*ready*|*merge*|*PullRequest*|*pulls*) ;; *) continue ;; esac
    s="$(lead "$seg")"
    [ -n "$s" ] || continue
    # A comment, as far as the next separator.
    case "$s" in '#'*) continue ;; esac
    has_re " $s" "^ (${TEXTCMD})([[:space:]]|$)" && continue
    s=" $s "
    ss() { has_re "$s" "$1"; }
    # When the segment's command is gh itself, only that command counts, so a title or body that
    # mentions `gh pr ready` is text. Behind anything else (bash -c, npx, eval) it is matched
    # wherever it appears.
    A=""; ss '^ gh[[:space:]]' && A="^ "
    # `gh pr create --help` opens nothing, when gh is the command itself and --help comes first.
    if ss "${A}${GHPR}(create|new)([[:space:]]|$)" && ! { [ -n "$A" ] && ss "^ ${GHPR}(create|new)[[:space:]]+--help([[:space:]]|$)"; }; then
      # --draft has to come straight after create, so the word in a title or body cannot pass.
      ss "${A}${GHPR}(create|new)[[:space:]]+(--draft|-d)([[:space:]]|$)" \
        || block "opening a pull request that is not a draft in $mode mode. Use 'gh pr create --draft ...' with --draft first; the user marks it ready"
      ss '[[:space:]](--draft|-d)=' && block "opening a pull request with --draft given a value in $mode mode. Use a bare --draft"
    fi
    if ss "${A}${GHPR}ready([[:space:]]|$)"; then
      ss '[[:space:]]--undo([[:space:]]|$)' || block "marking a pull request ready for review in $mode mode (the user does that after reading the draft)"
    fi
    ss "${A}${GHPR}merge([[:space:]]|$)" && block "merging a pull request in $mode mode"
    # The same three through the API (gh api, or a GraphQL call sent another way).
    if ss '(gh[[:space:]][^;&|]*api|curl|graphql)'; then
      ss 'markPullRequestReadyForReview|mergePullRequest|enablePullRequestAutoMerge' \
        && block "marking ready or merging a pull request through the API in $mode mode"
      if ss 'createPullRequest'; then
        ss 'draft[[:space:]]*[:=][[:space:]]*true' || block "opening a pull request that is not a draft through the API in $mode mode (send draft: true)"
      fi
    fi
    if ss 'gh[[:space:]][^;&|]*api[[:space:]][^;&|]*/pulls([[:space:]?]|$)'; then
      creating=0
      ss '(-X[[:space:]]*|--method[[:space:]=]+)POST' && creating=1
      if ss '[[:space:]](-f|-F|--field|--raw-field|--input)[[:space:]=]' && ! ss '(-X[[:space:]]*|--method[[:space:]=]+)GET'; then creating=1; fi
      if [ "$creating" -eq 1 ]; then
        if ! ss 'draft=true' || ss 'draft=false'; then
          block "opening a pull request that is not a draft through the API in $mode mode (send draft=true)"
        fi
      fi
    fi
    ss 'gh[[:space:]][^;&|]*api[[:space:]][^;&|]*/pulls/[^/[:space:]]+/merge' && block "merging a pull request through the API in $mode mode"
  done <<SEGS
$(segments "$clj")
SEGS
fi

# Project and user extensions. A regex grep can't read blocks too: a rule that can't be evaluated
# protects nothing, and the person who wrote it believes it does.
# extra <regex> <where it came from>
extra() {
  printf '%s' "$cx" | grep -Eq -- "$1" 2>/dev/null
  case $? in
    0) block "matches $2: $1" ;;
    1) ;;
    *) block "$2 has a regex grep cannot read ($1), so that rule cannot be checked. Fix the regex" ;;
  esac
}
[ -n "${HARNESS_EXTRA_BLOCK_REGEX:-}" ] && extra "$HARNESS_EXTRA_BLOCK_REGEX" "HARNESS_EXTRA_BLOCK_REGEX"
if [ -f "$root/.harness/blocked-commands.txt" ]; then
  while IFS= read -r re || [ -n "$re" ]; do
    case "$re" in ''|'#'*) continue ;; esac
    extra "$re" "project rule (.harness/blocked-commands.txt)"
  done < "$root/.harness/blocked-commands.txt"
fi
exit 0
