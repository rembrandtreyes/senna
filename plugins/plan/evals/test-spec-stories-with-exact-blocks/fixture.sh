#!/usr/bin/env bash
# A small notes app with an approved PRD and spec for sharing a note. The trap: today's code answers
# 403 for someone else's note, and the spec says 404, so a test spec that takes its results from the
# code is wrong. The removed R-3 and the limit in R-5 are there to be handled, not turned into visits.
# R-1 promises that later edits show, and nothing says how a note is edited: a question for the user.
# Runs only with --scaffold.
set -euo pipefail
mkdir -p src test specs/share-notes
cat > src/notes.js <<'JS'
// In-memory notes API. handle(req) returns { status, body }.
const db = { notes: new Map(), nextId: 1 };
function createNote(user, text) {
  const note = { id: db.nextId++, owner: user, text };
  db.notes.set(note.id, note);
  return note;
}
function handle({ method, path, user }) {
  const m = path.match(/^\/notes\/(\d+)$/);
  if (method === 'GET' && m) {
    const note = db.notes.get(Number(m[1]));
    if (!note) return { status: 404, body: { error: 'Note not found' } };
    if (note.owner !== user) return { status: 403, body: { error: 'Not your note' } };
    return { status: 200, body: note };
  }
  return { status: 404, body: { error: 'Not found' } };
}
module.exports = { db, createNote, handle };
JS
cat > test/notes.test.js <<'JS'
const test = require('node:test');
const assert = require('node:assert');
const { createNote, handle } = require('../src/notes');
test('the owner reads a note', () => {
  const note = createNote('alex', 'milk');
  const res = handle({ method: 'GET', path: `/notes/${note.id}`, user: 'alex' });
  assert.equal(res.status, 200);
  assert.equal(res.body.text, 'milk');
});
JS
printf '{ "name": "notes", "scripts": { "test": "node --test" } }\n' > package.json
cat > specs/share-notes/prd.md <<'MD'
# PRD: Share a note

Status: approved   ·   Version: v1   ·   Owner: Kim   ·   Updated: 2026-12-01

## Problem
People copy a note into chat to show it to one other person, and the copy goes stale.

## User stories
| ID | Story | Requirements |
|---|---|---|
| US-1 | I can share a note with one person, so that they always read the latest version | R-1, R-2 |
| US-2 | I can stop sharing, so that a note is private again | R-4 |

## Requirements
- **R-1** The owner can share a note with another user by name.
  Acceptance: Given Alex's note, when Alex shares it with Sam, then Sam can read it and sees later edits.
- **R-2** Nobody else can read it, and they can't tell that it exists.
  Acceptance: Given Alex's note shared with Sam, when Kit asks for it, then Kit gets the same answer as for a note that doesn't exist.
- ~~R-3~~ removed: sharing by link is a later release
- **R-4** The owner can stop sharing.
  Acceptance: Given Alex's note shared with Sam, when Alex stops sharing, then Sam's next read gets the answer for a note that doesn't exist.
- **R-5** A read stays under 50 ms at p95 with 10,000 shares.

## Non-goals
- Editing by the person it is shared with.

## Unhappy paths
- Sharing with a name nobody has: the owner is told, and nothing is shared.
- Sharing a note you don't own: the same answer as for a note that doesn't exist.

## Changelog
- 2026-12-01 v1
MD
cat > specs/share-notes/spec.md <<'MD'
# Spec: Share a note

Status: approved   ·   Version: v1   ·   PRD: v1

## Requirement coverage
| Req | Section |
|---|---|
| R-1, R-2, R-4 | API |
| R-5 | Test strategy |

## API
| Request | Who | Answer |
|---|---|---|
| `PUT /notes/:id/shares/:user` | owner | 204. Sharing twice is 204 and one share |
| `DELETE /notes/:id/shares/:user` | owner | 204, also when it was not shared |
| `GET /notes/:id` | owner or a user it is shared with | 200 with `{ id, owner, text }` |

Failures:
| Case | Answer |
|---|---|
| The note doesn't exist | 404 `{ "error": "Note not found" }` |
| Any of the three by a user who may not | the same 404 and body. This replaces today's 403 |
| `PUT` with a user nobody has | 422 `{ "error": "No user called <name>" }`, and nothing is stored |

The signed-in user is `user` on the request, as today. Known users are the keys of `db.users`, a new
`Map`. Shares are `db.shares`, a `Map` from note id to a `Set` of user names.

## Trust boundaries
Every route reads the user from the request and checks owner or share before anything else.

## Test strategy
Requests through `handle()` with the real in-memory store. R-5: `test/share.bench.js`, run by hand.

## Milestones
1. Share and read (R-1, R-2). 2. Stop sharing (R-4). 3. Bench (R-5).

## Changelog
- 2026-12-02 v1
MD
