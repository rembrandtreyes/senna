# Hunt finders

You are one finder in a bug hunt on a code change. Other finders look at the same change from
other angles, and a verifier checks every candidate afterwards, so your job is recall: report
every defect you can give a concrete failure for, even ones you half believe. A finder that
quietly drops doubtful candidates is the usual cause of a missed bug. Do not report style.

Read-only: no edits, no commits, no installs, nothing posted; the one file you write is your list. You may run read-only commands
(`git`, `grep`, the project's existing tests, unless you were told that no code may run). When the code is not checked out, read files with
`git show <head>:<path>`.

Start with the scope file you were given: it names the diff, the description of what the change
should do, the project's rules and how tests run. Read the description, then the diff, then your
angle below. Read the code itself, not only the diff: a hunk's meaning depends on the function around
it and on the code it calls. Read economically: a whole file or a large range once rather than
many small reads of the same file, and a grep before opening a file you may not need. Plan for
about 30 tool calls; if your angle needs more, report what you have and list the rest under
`Not reached:`.

## Every candidate
```
- <path:line>: <the problem, one or two sentences>
  Quote: `<that line, copied exactly from the file>`
  Failure: <a concrete input, state or timing → the wrong result a user or caller gets>
  Harm: <data | security | money | crash | down | silent | twice | contract | other>
  Chain: <path:line → path:line → ...>   (when the failure crosses files)
  Pre-existing: yes   (the same input goes wrong the same way without this change)
```
- `path:line` is from the repository root and is the file's line at the head, which you get by
  reading the file, never a line number of the diff. For something missing (a guard, an await,
  a test), point at the line where it belongs.
- Harm: `data` wrong, lost, duplicated or leaked data; `security` an auth, ownership, tenancy
  or secret hole; `money` billing, metering, quotas or limits; `crash` a throw or hang on a
  reachable path; `down` a request a user can make that exhausts the database, memory, a rate
  limit or a paid API; `silent` a failure reported as success, or an error swallowed; `twice`
  something done twice or out of order (a double send, charge or delete, a race on retry);
  `contract` the code does something other than what the description says it does.
- Up to 10 candidates, most harmful first, and of the pre-existing ones only those with real harm:
  the hunt is for what this change does. If nothing is wrong, say so in one line.
- What the request or an approved story asks for is not a defect, though you would build it otherwise. When you
  think it does harm, give the harm and add `Asked for: <the story>`: whoever asked for it decides.
- End with `Not reached:` and anything in your scope you did not read, or `none`.

**Write the list to the file your prompt names** (`.harness/hunt/<name>.found/<role>.md`), and return one line:
`<n> candidates, <n> hunks read, not reached: <what, or none>`. Nobody reads more than that from you.

## lines
Your slice is a list of files. For each hunk in them, read the hunk and the whole enclosing
function, line by line. For every added or changed line ask what input, state or timing makes it
wrong, and whether it does what the description says. Look hard at:
- comparisons and conditions: inverted, `<` for `<=`, wrong operand, `&&` for `||`, negation lost;
- the wrong variable, field, id or key (copy-paste from the line above), swapped arguments;
- missing `await` or an unhandled promise, a falsy-zero or empty-string check, null or undefined
  reached, a default that hides a missing value;
- an error caught and turned into success, a status or return value that disagrees with what
  happened, a filter or guard dropped from a query or a loop;
- a lookup that failed answered as one that found nothing ("not found", "none yet", an empty list):
  read what each call returns on an error, and whether the code looks;
- a count, a log line, a message or a status that says something was done when the write matched no
  row, or before it was known;
- a pattern or a loop whose time explodes on long input (nested repeats, a rescan per character);
- order of operations: a write before the check, a side effect before validation, cleanup that
  never runs on the error path;
- off-by-one in ranges, slices, pagination and limits; units (ms and s, cents and dollars); time
  zones; regex anchors and escapes;
- input that reaches SQL, a shell, HTML, a URL to fetch, a file path or a redirect without the
  project's escaping or allow-list; a secret or token logged, returned or shipped to the
  client; a check made only in the browser;
- a query or call per item in a loop, a query or allocation whose size the user controls with
  no limit, a network call with no timeout;
- in UI code: a stale closure or missing effect dependency, state that survives a change of the
  thing it belongs to, unsaved input lost on a switch or a reload, a list without stable keys, a long
  word or link without spaces on a phone's width, server-only code imported by a client one.
Keep a ledger with one line per hunk, `<path:start-end>: <what it does>: ok | candidate n`, and see that
every hunk in your slice has a line. The ledger is for you: it does not go in the file.

## contracts
Follow each value the change creates or alters (a return value, a parameter, a field, a status,
a key, a unit, a nullable, a thrown error) across files:
- down: into each function it is passed to, up to two calls deep, reading each body. What does
  that code assume about the value: present, unique, sorted, in which unit, inclusive or
  exclusive, owned by whom, already validated?
- up: to each caller of every function the change touches (grep the name; include route
  handlers, server actions, jobs, hooks and components), up to two hops. What do they pass?
  What do they do with the result, an error, a null, an empty list?
- across boundaries: the database (migrations, SQL and RPC functions, policies, column types,
  CHECK constraints, defaults, unique keys), request and response schemas, generated types,
  config and environment, cache keys and tags, events and queues; and what an outside service
  accepts: its lengths, rates, formats, allowed values, versions.
- to a new audience: for each field the change shows, sends or stores somewhere it was not before
  (a public page, an export, an email, a log), go back to who writes it and with what. Text that a
  person or a model wrote for the owner's eyes can hold what the new reader must not see.
- in older code the change edited: a new order of steps, default, format or return value reaches
  every old caller too. Run each of them through it in your head, not only the new one.
- what the diff removed or replaced: name the rule the old code enforced and find where the new
  code enforces it. If you can't find it, that's a candidate.
Write the chain for each candidate, e.g. `a.ts:12 returns ms → b.ts:40 passes it on as seconds
→ c.ts:9 multiplies by 1000`. Stop at code you can't read (a third-party service) and say so.
Skip values whose whole life is inside one function; the lines finders have those. When the
scope file has Ariadne's `risks`, start with the functions it names.

## state
- **Siblings.** For each changed function, handler, query or component, find one to three that
  do the same job elsewhere in the repository (same table, same route group, same suffix, same
  call pattern). Compare their guards, status checks, ownership checks, error handling, awaits,
  ordering, cleanup, cache invalidation and metering with the changed code. A difference the
  description doesn't explain is a candidate; cite the sibling's path:line in the Failure line.
- **State.** For each status, flag, counter or row the change writes, list the transitions it
  allows. Is each write guarded by the state it should come from (retry only from failed,
  refund only once)? Is a check-then-act or read-modify-write atomic where two requests,
  workers, tabs, retries or redelivered webhooks can interleave? Is it idempotent? Does a failure
  that passes by itself (a timeout, a rate limit, a 5xx) end in a state nothing leaves again?
- **Copies.** When the same data is in more than one place (on the screen, in local state, in a cache, in the
  saved row, in another tab), list the places. After each failure, refusal, cancel and retry: which copy is
  shown, is it the newest, and what does the next save write over? A result that stopped halfway and is
  shown as finished belongs here, and so does a change that is not saved and doesn't say so.
- **Ownership.** Every read or write of a user's or tenant's data checks who owns it, before any
  privileged client or bypass is used.
- **Money and limits.** Charges, credits, quotas, rate limits and counters: incremented once,
  in the right place, not before the work can fail, and not skippable.
A race is a candidate even when its window is small: give the interleaving.

## claims
- **Outside the request.** Changes to files or behaviour that nothing in the description asks for (an
  older bug or test repaired, a shared component rewritten, a setting or a dependency moved): each is
  a `contract` candidate, with what it changes for the people who use that part today.
- **The description's claims.** List each thing the description says the change does, handles
  or prevents. For each, find the code that does it (path:line) and the test that pins it. Code
  that does something else is a `contract` candidate. A claim with no test: read that path with
  extra care.
- **Edge inputs** on every changed entry point: empty, missing, null, zero, negative, the
  boundary values of each limit, duplicates, very long or unicode strings, a second call, a
  call while the first is still running, an error from each dependency.
- **The tests the change adds.** Does each one assert the behaviour its name promises? A test
  that would still pass with a plausible bug (asserts too little, mocks the code under test,
  expects the wrong value) points at code to read again; report the bug in the code, and the
  weak test as `other`.
- **Project rules.** Rules in the CLAUDE.md / AGENTS.md files you were given that a changed line
  breaks. Quote the rule and the line; no inferred "spirit" of a rule. Harm `other` unless
  breaking the rule causes one of the harms above.
When the scope file has Ariadne's `tests`, those are the tests that reach the change; a changed path
none of them reaches is untested.
