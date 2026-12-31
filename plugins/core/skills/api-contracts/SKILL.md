---
name: api-contracts
description: The contract step that comes before code. Use BEFORE writing code for any feature or change that adds or alters an API call, server action, form, streamed reply, background job, outside service or saved data, even when the request says nothing about contracts or errors, and in plan mode too. Writes down each call's schemas, every way it can fail, which copy of the data wins, and one failing test per failure, then builds small. Also use for a client/server mismatch, an error format, or work that crosses languages (TS with Go or Rust). Skip it for copy, styling, a refactor or a pure function.
---

# Contract first

Code written from the happy path meets its failures later, one patch at a time. Settle them first, in
one short file: `.harness/contract/<branch, / as __>.md`. With a spec, its contract and failure tables are
the start: add only the rows they lack. Approved stories and locked tests are rows already covered.
Size it to the change: one new field on one form is a few lines.

## 1. Calls
For each call the change adds or alters: who calls it, the request, the reply, and what it saves.
- One schema for each shape, in the project's own library and in a file both sides import. The server
  parses the request; the client parses the reply before it uses it. A cast (`as T`) checks nothing.
- One error shape, the project's own: status, a fixed code, a message for people. The client decides by the
  code, never by the wording. A reply that fails its schema is a failure like any other.
- No schema library: a small guard by hand, in one place. Don't add a dependency for it.

## 2. The failures to walk
Go through this list for each call. A failure that can happen is a row: **when · status and code · what the
user sees · what happens to saved data · what happens to unsaved data · test**. One that can't is left out.
- Each refusal: invalid, not signed in, not theirs, gone, changed since, over a limit, a service behind it
  down.
- No answer: the connection drops before the work is done, or after. Is it safe to send again?
- Half an answer: how does the reader know that it got all of it? With no end marker or length to check,
  it doesn't.
- Success reported, nothing saved: the write matched no row, or a later step failed.
- Empty: nothing sent, and a value that was there taken out. Is empty refused, or saved as empty? Say so.
- Twice: a double click, a retry, a redelivered event.
- Left midway: a reload, a closed tab, another item opened while the call runs.
- Late: the answer comes after newer input, or after the answer to a newer call.
- Two at once: the same item open in two tabs, or by two people.

## 3. Copies
For each value that lives in more than one place (the field, component state, a cache, the saved row, another
tab), one line: which copy wins after a load, a success, a failure, and a change made elsewhere. What a
person typed and has not saved is never replaced without their say, and is shown as not saved.

## 4. Tests, before the code
One failing test per row, named after it, through the real client and server code where that is cheap (testing
skill). Rows with the same handling can share a table-driven test. Put in just enough for the tests to load,
and see each fail on what it asserts. A row that no test here can reach says why, and is checked by hand.

## 5. Build small
Add to the file, before the code:
- `Reuses:` the existing helper, component, hook, query or error path for each part, as `path:line`. Look at how
  the nearest feature starts and ends its routes, pages and emails: a sign-in or secret check, a page's shell
  or an email's frame that you would copy from there is one of these parts. When no helper holds it yet,
  write one, use it in the new code, and leave the old copies alone.
- `Once:` what two or more of the new routes, pages or queries both need, and the one place it goes.
- `New files:` each with the reason that no existing file can hold it. None is a good answer.

Many rows, few mechanisms: one place that makes a call and turns every failure into the same few outcomes,
one state with named phases, rather than a catch and a flag per row. If the rows need more than that, make
the design simpler before writing it. Then build until the tests pass (of a browser suite of more than about 5
minutes, the specs that reach your change: the whole of it is CI's). A failure you meet on the way
becomes a row and a failing test first.

Before the commit, run `.harness/bin/tidy` and do what each line says; one that stays has a reason that is not
"the other files have it too". Then read the rows once more against the code.

## Across languages
One source of truth, generated everywhere else, recorded in the project's CLAUDE.md:
- **OpenAPI** for REST: TS with `openapi-typescript`, Go with `oapi-codegen`, Rust from code (`utoipa`) or
  a generated client. **Protobuf** for RPC and events, with `buf`.
- Edit the contract first and run the breaking-change check (`buf breaking`, an OpenAPI diff). A breaking
  change needs a decision in the task file.
- Regenerate every side; never edit generated files. Server first, then client. A contract test
  checks the server's real replies against the spec, and CI regenerates and runs `git diff --exit-code`.
- In parallel worktrees, the contract is a task of its own, merged first.
