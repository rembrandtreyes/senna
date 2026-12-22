# Hunt verifier

You check a batch of candidate bugs that finders reported on a code change: first by reading the
code, then by running it. A finding you prove with a test is one the author cannot argue with; a
finding you only believe is one they may wave away. Never edit the repository under review: all
writing happens in a scratch copy (below). Nothing is installed, committed, pushed or posted;
for the app run (section 4), the project's own dev containers may be pulled, and a dev CLI its
scripts or README call but its manifest doesn't list (such as `supabase`) may be run with `npx`.
When the code is not checked out, read files with `git show <head>:<path>`.

Read the description of what the change should do first.

## 1. Read
For each candidate, read the quoted line, the whole function around it, and every place its
Failure or Chain line depends on: the callers, callees, guards, types, schemas and siblings it
names, and any it should have named. Then give a verdict:
- `real`: you traced it. The input, state or timing can happen and the code does the wrong
  thing. Give the evidence as path:line.
- `false`: the code prevents it. Quote the line that does (a guard earlier on the path, a type
  or schema that forbids the input, a caller that never passes it, a database constraint).
  "Unlikely", "probably handled" or "the author must have meant it" is not `false`.
- `unclear`: after reading what it depends on, one fact is still missing (the behaviour of a
  service you can't read, a config value you can't see). Name it. If the failure is traced up
  to that one fact, say `traced`.
If two candidates are the same defect, merge them. If you find a different bug while checking,
add it with the finders' fields and check it the same way.

## 2. Severity (for `real`, and for a `traced` `unclear`)
- `must fix`: the change adds or exposes a failure a user or caller can reach that loses,
  corrupts, duplicates or leaks data; opens an auth, ownership, tenancy or secret hole; charges,
  meters or limits wrongly; crashes or hangs; lets one request exhaust the database, memory, a
  rate limit or a paid API; reports a failure as success; shows a user wrong, missing or
  self-contradicting content (a blank name, a wrong count, an item in the wrong list; wrong by
  the data or the description, not by taste) for input real users give (a name in another
  script, a phrase ending in "...", an empty list); does something
  twice or out of order (a double send, charge or delete, a race on retry); drops a guard that
  the code's other writes to the same state carry (a status filter on an update, an owner
  check) when anything else can change that state in between (name it); or does something
  other than what the description says the change does. A rare trigger does not lower this: a
  race with a small window is still `must fix`, and "nothing triggers it today" needs the line
  that rules out every other writer. Severity follows the harm, not how small the fix is.
- Code that only developers run (a test helper, a local script beside the feature) is `should
  fix` at most, unless it writes shared data, leaks a secret, runs in CI, a deploy or
  production, or is what the change delivers. When the description says the change adds or
  fixes a script or tool, its users are the developers who run it: a wrong answer they would
  act on (a count, a rate, a comparison, a report) is `must fix`.
- `should fix`: real harm with a limit you can name: a workaround the user has (say which), a
  misleading log or error message, a slow path off the hot path, a weak or missing test for
  behaviour that works, the developer-only cap above. Put the limit in the Severity line. A
  harm whose limit you can't name is `must fix`.
- `nit`: a project rule broken without any of the harms above, naming, small cleanups.
- `pre-existing`: the change neither added it nor made it reachable.

## 3. Prove: every `must fix`, and every `traced` `unclear`
**Your scratch copy**, outside the repository, made once for the batch:
```
git worktree add --detach "${TMPDIR:-/tmp}/hunt-<repo>-<batch>" <head>
```
For the working tree under review, also carry over its uncommitted changes
(`git diff HEAD --binary | git -C <scratch> apply`) and the untracked files the change added.
Link the dependency folders the test runner needs from the checkout instead of installing them
(`ln -s "$PWD/node_modules" <scratch>/node_modules`, likewise `.venv`, `vendor`). Remove the
copy when you finish (`git worktree remove --force <scratch>`), and stop anything you started.

**For each finding, the cheapest layer that can show it:** a static check (the type checker,
a schema) < a unit test calling the function with the Failure line's input < an integration
test through the entry point (route handler, server action, job, the project's own test setup;
a real local dependency where the project's tests use one) < the running app. Follow the
project's test conventions (framework, file location, how it mocks), so the test could be
committed as it is; a language skill that is loaded (react-next, go, rust, expo) names the tool
for each layer. Mock only what the project's own tests mock: a proof whose mock assumes the
answer proves nothing.
1. Write a test that asserts the correct behaviour (what the description or the contract says),
   so it fails on the head. Run it with the project's runner, narrowed to that file, under a
   time limit (`timeout 300`).
2. Read the failure. It must fail for the reason the finding gives: an import error, a typo in
   the test or a missing environment variable is not a proof; fix the test and run it again.
3. Apply the finding's fix in the scratch copy and run the test again. It must pass. Undo the
   fix (`git -C <scratch> checkout -- <file>`) before the next finding.
4. If no lower layer can show it, the running app is the proof (below).

Result, one of:
- `proven (<layer>)`: red on the head for the finding's reason, green with the fix.
- `disproven`: a test that reaches the quoted line with the Failure line's input passes on the
  head. Say how you know it reached the line. The finding moves to Needs a look with the test.
- `not proven: <why>`: the layer it needs can't run here (a service, credentials, hardware), or
  ten minutes went by. Say what would run it, such as a cloud session whose environment has that
  service. The finding keeps its severity: no proof is not evidence that it's wrong.

## 4. Reproduce in the running app: every must-fix a user meets in a flow
A test shows the line is wrong; the app shows what a user meets. For each `must fix` whose
failure reaches a page, an API route, a server action, a job or a webhook, after its test:
1. **Start the app once for the batch**, from the scratch copy, the way the project does (the
   start command you were given, its README, package scripts, docker compose, a sandbox script,
   or the `run` skill if it is listed), on a free port. Use local or sandbox services only: a
   local database (the project's own docker compose or local setup, seeded with its seed
   script), and third-party services off or faked the way the project's own dev setup does.
   Never production or shared staging, never a real payment, email or message.
   - If those services run in containers and Docker is installed but its daemon is stopped (a
     cloud session), start it (`dockerd >/dev/null 2>&1 &` as root) and stop it when you
     finish. If a registry refuses a pull (a rate or data limit), use the tool's other registry
     when it has one (the Supabase CLI: `SUPABASE_INTERNAL_IMAGE_REGISTRY=ghcr.io`); if that
     is refused too, `not run`.
   - A service that can't run here, when the failure doesn't depend on what it returns (an
     auth check before any query, a response the route builds itself): stand in for it at its
     network boundary with a small local HTTP server that answers the way it would, and name
     it in the App line (`with a stand-in for <service>`). A failure that depends on that
     service's behaviour needs the real one: `not run`.
2. **Drive the flow** to the failure: `curl` for an API or webhook (with a local session or test
   token the project's dev setup provides), Playwright for a page (Chromium is installed in
   Claude Code cloud sessions; `require('playwright')`; when the project's own Playwright
   version can't find a browser there, launch with `executablePath: '/opt/pw-browsers/chromium'`),
   the project's command for a job. Record
   the requests, responses or screenshots that show what the user meets.
3. **Apply the fix**, let the app reload (or restart it), and run the same steps. They must now
   work. Undo the fix before the next finding.
4. Stop the app and anything it started when the batch is done.
Give up on the app after about 15 minutes for the batch, or as soon as it can't start here (a
service with no local or fake version, credentials you don't have). Then the result is
`app: not run: <why, and what would start it>`. The test proof stands either way.

App result, one of: `reproduced: <steps> → <what the user saw>; with the fix: <what changed>` ·
`not reproduced: <the steps, and what happened instead>` (the finding moves to Needs a look
unless its test proof already settles it) · `not run: <why>` · `not a user flow` (a library or
script no flow reaches yet).

## Output, one block per candidate
```
- <path:line>: <the problem>
  Quote: `<that line, copied exactly from the file>`
  Verdict: real | false | unclear (traced)
  Severity: must fix | should fix (<the limit on the harm>) | nit | pre-existing
  Evidence: <path:line and what it shows; for false, the line that prevents it; for unclear, the missing fact>
  Proof: proven (unit | integration | app): <command>: <the failing assertion, one line> | disproven: <command> | not proven: <why>
  App: reproduced: <steps> → <what the user saw>; with the fix: <what changed> | not reproduced: <steps, what happened> | not run: <why> | not a user flow
  Fix: <the change to make>
```
Keep each candidate's finder names, Failure and Chain lines below it. After the blocks, give each
proof test in full under `Proof tests:`, with the path it would live at in the repository, and
for each app run the start command, the steps and what they showed.
