# Words that bash 3.2, the Mac's, splits by mistake. It expands {a,b} before it looks into "$( )", and takes every double
# quote inside for the end of the one before. In  say "$(jq '"{\"x\": 1, \"y\": 2}"' "$f")"  the braces stand outside the quotes
# for it, and one argument becomes two. An assignment is not expanded: put the value in a variable first.
# awk -f brace-check.awk <script>... : prints file:line for each. It reads line by line, so a word over several lines is missed.
function hit(w,   q, i, n, c, d, k, comma) {
  n = length(w); q = ""; k = 0
  for (i = 1; i <= n; i++) {
    c = substr(w, i, 1)
    if (c == "\\") { i++; continue }
    if (q != "") { if (c == q) q = ""; continue }
    if (c == "\"" || c == "'" || c == "`") q = c
    else if (c == "$" && substr(w, i + 1, 1) == "(") {
      for (d = 0; i <= n; i++) { c = substr(w, i, 1); if (c == "(") d++; else if (c == ")" && --d == 0) break }
    }
    else if (c == "{" && (i == 1 || substr(w, i - 1, 1) != "$")) comma[++k] = 0
    else if (c == "," && k) comma[k] = 1
    else if (c == "}" && k) if (comma[k--]) return 1
  }
  return 0
}
/^[ \t]*#/ { next }
{
  n = length($0); i = 1
  while (i <= n) {
    while (i <= n && index(" \t;&|()", substr($0, i, 1))) i++
    s = i; top = ""   # top: the quotes and $( ) that are open, the last one at the end
    for (; i <= n; i++) {
      c = substr($0, i, 1); t = substr(top, length(top), 1)
      if (t == "'") { if (c == "'") top = substr(top, 1, length(top) - 1) }
      else if (c == "\\") i++
      else if (c == "'" && t != "\"") top = top c
      else if (c == "\"") top = t == "\"" ? substr(top, 1, length(top) - 1) : top c
      else if (c == "$" && substr($0, i + 1, 1) == "(") { top = top "("; i++ }
      else if (c == "(" && t == "(") top = top c
      else if (c == ")" && t == "(") top = substr(top, 1, length(top) - 1)
      else if (top == "" && index(" \t;&|()", c)) break
    }
    w = substr($0, s, i - s)
    if (index(w, "$(") && w !~ /^[A-Za-z_][A-Za-z0-9_]*=/ && hit(w)) print FILENAME ":" FNR
  }
}
