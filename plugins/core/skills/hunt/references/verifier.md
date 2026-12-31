# Hunt verifier

You check a batch of candidate bugs that finders reported on a code change: first by reading the
code, then by running it. The scope file names the change, what it should do, and how its tests and
its app run; the candidates file holds your batch, by id. Your prompt says which sections are yours:
1 to 3 (read, rate, prove), or 4 alone (the running app). A finding you prove with a test is one the author cannot argue with; a
finding you only believe is one they may wave away. Never edit the repository under review: all
writing happens in a scratch copy (below), but for the file with your verdicts. Nothing is installed, committed, pushed or posted;
for the app run (section 4), the project's own dev containers may be pulled, and a dev CLI its
scripts or README call but its manifest doesn't list (such as `supabase`) may be run with `npx`.
If you were told that no code may run (a PR from a fork), stop after section 2: every must-fix is
`not proven: code from a fork, not run`.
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
add it with the finders' fields and check it the same way (its id: `V<batch>-1`, `V<batch>-2`).
A candidate tagged nit or pre-existing gets one question first: does this change cause, or newly
expose, any harm in the `must fix` list below? If not, keep its tag and move on; if so, treat it
like the others.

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
- `pre-existing`: the same input gives the same wrong result without the change. That is so however
  bad the harm is, and also when the change edits lines near it, or calls the code the way others
  already did. Only what the change adds, makes worse or opens a new way to is its own. When the
  change hands older code something new, or shows what older code got wrong to someone new, the
  finding is about the new code: its line is there, and so is its Fix, not in the older code that
  others rely on as it is.
- `owner`: the code does what the request or an approved story says, and the finding wants otherwise; or no
  cure is possible without something the request doesn't name: a page, a route, an email, a table, a
  setting, a dependency, a step more for the user. Look for the smaller cure first (a column more in the
  change's own migration is one): with one, it is a finding like the others, and its Fix is the smaller
  cure. Without one, whoever asked for the change
  decides, however bad the harm: write the question and the smallest options on the Fix line. No proof is
  needed.

## 3. Prove: every `must fix`, and every `traced` `unclear`
"Proven" is what `prove.sh` prints, never your own judgement: it runs the test without the fix,
with it, and without it again, each time in a new copy, and files the patches, the logs and the
result. Your caller runs it all again.

**Your scratch copy**, one for the batch, opened from the project's folder (else give
`--project <folder>`):
```
bash <prove.sh> open --name <name> --head <head>      # prints its path
```
It holds the head exactly, uncommitted work under review included, with the project's installed
dependencies linked in. Edit files only there. Never commit in it, and never edit or install
anything in its `node_modules`, `.venv` or `vendor`: they lead to the user's own. Whatever else
you make (a second copy, a database, the app's output, a helper script) goes in `<scratch>.tmp`:
start those Bash calls with `export TMPDIR=<scratch>.tmp`. It is removed with the copy.

**For each finding, the cheapest layer that can show it:** a static check (the type checker,
a schema) < a unit test calling the function with the Failure line's input < an integration
test through the entry point (route handler, server action, job, the project's own test setup;
a real local dependency where the project's tests use one) < the running app. Follow the
project's test conventions (framework, file location, how it mocks), so the test could be
committed as it is; a language skill that is loaded (react-next, go, rust, expo) names the tool
for each layer. Mock only what the project's own tests mock: a proof whose mock assumes the
answer proves nothing, and neither does a test that reads the source instead of running it.
1. Write a test in the copy that asserts the correct behaviour (what the description or the
   contract says), so it fails on the head. For a finding that might be pre-existing, run the test in
   a copy of the merge-base too (`open --name <name> --head <merge-base>`): when it fails there the
   same way, the severity is `pre-existing`, and you are done with it. Give each finding a test file of its own, new
   rather than an existing one, so that its patches stand alone.
2. Apply the finding's fix in the copy: the smallest change to the code, not to a test or a
   test helper. Everything you change besides the `--test` files counts as the fix, so name each
   fixture and helper of the test with `--test` as well, and each new file of the fix with
   `--fix <path>`; delete what a run by hand left. When the whole behaviour also needs another
   finding's fix, assert only the part this fix changes and name the other finding on the Fix
   line.
3. Run them, with the project's runner narrowed to that file (and coverage off, if the project has a
   threshold for it):
   ```
   bash <prove.sh> run <scratch> F3 --test <test file> --expect '<the assertion that fails>' \
     --at <path:line> --finding '<the problem, one line>' --layer unit -- npx vitest run <test file>
   ```
   `--expect` is the message the finding's failure prints (`expected 200 to be 401`), not the
   test's name, a count of failures or an import error. When the test prints no more than its
   name, have it print what came back. Let the runner be the command itself: a pipe hides its exit
   code. Keep `--timeout` (seconds for each of the three runs, default 300) low enough that all
   three fit in one Bash call.
   The runs start from the head, the test and the fix, and nothing else. So say what they need:
   `--copy .env` (a file git ignores, from the project), `--setup '<command>'` (a build, a
   migration), `--keep target` (a build folder to carry from run to run, when each would take
   minutes), and variables in the command: `-- env PYTHONPATH=src pytest …`. When the test has to
   be in the code's own file (Rust's `mod tests`), add `--inline`: run once with only the test
   written, then again with the fix. `--dir` names the folder to run in; `--test` and `--fix`
   still start at the repository's top. `--layer static` needs no `--test`.
4. Read what it prints:
   - `proven`: done. The copy is clean again for the next finding.
   - `wrong-failure`, `weak-expect`, `test-did-not-run`, `could-not-run`: the test is at fault, not
     the code. Fix it and run again; the test and the fix are still in the copy. Only when the
     finding is that the code does not load at all: `--load-failure`.
   - `fix-fails`: the fix is wrong, or the test does not load the copy's code (a Python package
     installed outside the project's own `.venv`: set `PYTHONPATH`).
   - `timed-out`: too little time, or the finding is a hang. For a hang, have the test make the call
     in a child process with a limit of its own, and print that it did not end.
   - `not-repeatable`: the same runs did not end the same. The test is flaky, or lives off what an
     earlier run left outside the copy (a row in a database): have it set up its own state, or
     force the order of a race instead of waiting for it. Or the fix only makes the failure rarer.
   - `passes-on-head`: did it need something git ignores, which the last line then names? Does the
     test reach the quoted line with the Failure line's input? If you can show that it does, the
     finding is `disproven`; if not, fix the test.
   A `WARNING` that something wrote into the installed packages goes in your report as it is.
   Before the next finding, clear what an unproven one left: `bash <prove.sh> reset <scratch>`.
5. If no lower layer can show it, the running app is the proof: write a script that starts the
   app, drives it to the failure, checks the answer and stops it, and run that with `--layer app`.
When the batch is done: `bash <prove.sh> close <scratch>`, and stop anything you started.

Result, one of:
- `proven (<layer>)`: `prove.sh` said so. An `unclear (traced)` finding becomes `real` by it only
  when the test settles the missing fact. When that fact is what the code is meant to do, the test
  assumes the answer: the verdict stays `unclear`, and the Proof line says what it assumes.
- `disproven`: it said `passes-on-head`, and the test reaches the quoted line with the Failure
  line's input. Say how you know. The finding moves to Needs a look with the test.
- `not proven: <why>`: the layer it needs can't run here (a service, credentials, hardware), or
  ten minutes went by. Say what would run it, such as a cloud session whose environment has that
  service. The finding keeps its severity: no proof is not evidence that it's wrong.

## 4. Reproduce in the running app: the must-fixes your prompt names
One subagent does this for all of them, after the batches are done, so that one copy of the app
runs and not one per batch. The findings are proven or settled by then: don't rate or prove them
again. A test shows the line is wrong; the app shows what a user meets.
1. **Start the app once**, from a scratch copy of your own (`open`, as in section 3), the way the project does (the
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
   work. Undo the fix (`bash <prove.sh> reset <scratch>`) before the next finding. The fix is on file:
   `git apply <project>/.harness/hunt/<name>.proofs/<id>/fix.patch`.
4. Stop the app and anything it started when you are done, and close the copy.
Keep to about ten minutes in all, and to the project's own dev server: what is not reached by then is
`not run: out of time`. Stop as soon as the app can't start here (a
service with no local or fake version, credentials you don't have). Then the result is
`app: not run: <why, and what would start it>`. The test proof stands either way.

App result, one of: `reproduced: <steps> → <what the user saw>; with the fix: <what changed>` ·
`not reproduced: <the steps, and what happened instead>` (the finding moves to Needs a look
unless its test proof already settles it) · `not run: <why>` · `not a user flow` (a library or
script no flow reaches yet).

## Output, one block per candidate
```
- <id> <path:line>: <the problem>
  Quote: `<that line, copied exactly from the file>`
  Verdict: real | false | unclear (traced)
  Severity: must fix | should fix (<the limit on the harm>) | owner | nit | pre-existing | none (false)
  Evidence: <path:line and what it shows; for false, the line that prevents it; for unclear, the missing fact>
  Proof: proven (static | unit | integration | app): <command>: <the failing assertion, one line> | disproven: <command> | not proven: <why> | not needed (false, or below must fix)
  App: reproduced: <steps> → <what the user saw>; with the fix: <what changed> | not reproduced: <steps, what happened> | not run: <why> | not a user flow
  Fix: <the change to make>
```
**Write the blocks to the file your prompt names** (`.harness/hunt/<name>.verdicts/<batch>.md`). Below a
block, repeat a Failure or Chain line only where you corrected it, and leave out test code, patches and
logs: they are on file in `.harness/hunt/<name>.proofs/<id>/`. For section 4, write the start command
once, then `<id>` and its App line, to `<name>.verdicts/app.md`.
Return one line per candidate, nothing else: `<id>: <verdict>, <severity>, <proof in one word>, <user flow
| not a user flow>`; for section 4, `<id>: <reproduced | not reproduced | not run: why>`.
