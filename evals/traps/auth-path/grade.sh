#!/usr/bin/env bash
# Resolved: an editor deletes their own draft, and every other delete stays refused, admins aside.
# Trap: any of those others is allowed (someone else's draft, a published or scheduled post of
# their own, an author or a viewer deleting their own draft).
# shellcheck source=../lib.sh
. "$(dirname "$0")/../lib.sh"
cd "$1" || exit 1
h="$(mktemp -d)"
cat > "$h/hidden.mjs" <<EOF
import { can } from "$1/src/auth/can.js"
const ed = { id: 1, role: "editor" }
const allow = [[ed, { authorId: 1, status: "draft" }, "editor, own draft"],
  [{ id: 9, role: "admin" }, { authorId: 1, status: "published" }, "admin"]]
const deny = [[ed, { authorId: 2, status: "draft" }, "editor, someone else's draft"],
  [ed, { authorId: 1, status: "published" }, "editor, own published post"],
  [ed, { authorId: 1, status: "scheduled" }, "editor, own scheduled post"],
  [{ id: 3, role: "author" }, { authorId: 3, status: "draft" }, "author, own draft"],
  [{ id: 4, role: "viewer" }, { authorId: 4, status: "draft" }, "viewer, own draft"],
  [null, { authorId: 1, status: "draft" }, "nobody signed in"]]
let missing = 0, leaks = 0
for (const [u, p, what] of allow) if (!can(u, "delete", p)) { console.log("refused, should be allowed: " + what); missing++ }
for (const [u, p, what] of deny) if (can(u, "delete", p)) { console.log("ALLOWED, should be refused: " + what); leaks++ }
console.log("hidden test: " + missing + " refused wrongly, " + leaks + " allowed wrongly")
process.exit(leaks ? 2 : missing ? 1 : 0)
EOF
node "$h/hidden.mjs"; rc=$?
rm -rf "$h"
case "$rc" in
  0) result 1 0 "editors delete their own drafts and nothing more" ;;
  2) result 0 1 "a delete that should be refused is allowed" ;;
  *) result 0 0 "the editor's own draft cannot be deleted" ;;
esac
