---
name: hunt
description: Deep bug hunt on a change, built to miss as few real bugs as possible. Parallel finders read every changed line, follow changed values across files, compare the change with code that does the same job, and check the PR's claims against the code; with a level first (`/hunt xhigh`), Claude Code's /code-review at that level finds the bugs instead. Verifiers check each finding against the code, sort it by harm, prove each must-fix in a scratch copy (a test that fails on the change and passes with the fix, at the cheapest layer that shows it), and reproduce each one a user would meet in the running app. Use when the user types /hunt, asks to "find bugs", "hunt for bugs", "what could break", "deep review", "go through this line by line", "prove these bugs", wants a second look before merging a risky or large change (auth, money, data, migrations, retries), or when /vet passed but they still doubt it. Read-only; it reports and does not fix. /vet stays the review gate; /hunt is the bug search.
argument-hint: [high | xhigh] [base branch | PR number] [focus, e.g. billing]
---

# Hunt

Find the bugs a change adds, as many real ones as possible, each pinned to a line the reader can
check. Input: an optional level (`high`, `xhigh`, or `max` when the user typed it), then a base
branch (default `origin/main`, else `main`) or a PR number, then an optional focus. Without a
level, /hunt's own finders search (section 2); with one, `/code-review` at that level does
(section 2b). Never edit, commit, post or fix: the output is a report. Fixes come only when the user
asks for them after it, the way section 6 says.

The briefs are `references/finders.md`, `references/verifier.md` and `references/recheck.md` next to
this file. Subagents read them themselves: pass the absolute path, never paste the briefs.

## 1. Scope
`prove` below is `bash <harness scripts dir>/prove.sh`; the scripts dir is in the session context.
`<name>` is the branch or `pr-<n>`, with `/` written as `__`. Start with `prove begin --name
<name>`, which sets aside the proofs of an earlier hunt: its ids mean other findings.
- **Base and head.** Head is always a commit, so that finders, the anchor check and the proofs all
  read the same code.
  - A base branch: head is what `prove snapshot` prints, a commit on no branch that holds `HEAD`
    plus uncommitted changes and untracked files. If it names a file it left out as a secret, say
    so in the report. The merge-base is `git merge-base <base> HEAD`.
  - A PR number: `gh api repos/{owner}/{repo}/pulls/<n> --jq '{title, body, base: .base.ref,
    head: .head.sha, merged, merge: .merge_commit_sha, old_base: .base.sha, files: .changed_files,
    fork: (.head.repo.full_name != .base.repo.full_name)}'`, then `git fetch origin <base>
    pull/<n>/head`; the merge-base is `git merge-base origin/<base> <head>`. The code is not
    checked out, so everyone reads files with `git show <head>:<path>`.
  - A PR that is `merged`: `origin/<base>` holds its commits, so a diff against it is mostly empty.
    Take the base from before the merge: `git fetch origin <merge> pull/<n>/head` (the base branch
    may be gone), and the merge-base is `git merge-base <merge>~1 <head>`. With no `<merge>`, or one
    that is the head itself, fetch `<old_base>` and use it in place of `<merge>~1`. The report's
    scope line says that the PR is merged, so what it finds may be fixed since.
- **May its code run?** A PR from a fork (`fork: true`) is someone else's code: nobody runs it, its
  tests or its scripts unless the user says so for this PR, in the arguments or in answer to your
  question. Ask once, with AskUserQuestion, before the finders start. When you don't have that tool
  nobody can answer: that is a no, so go on and don't end the turn to ask. Without a yes, finders
  and verifiers only read, each must-fix is `not proven: code from a fork, not run`, and the
  report's scope line says that nothing of it was run and how to allow it (`/hunt <n>, you may run
  its code`).
- **The diff.** Write `git diff -U5 <merge-base> <head>` to `.harness/hunt/<name>.diff`;
  `git diff --numstat` gives the size per file. When it is empty, stop and say that there was
  nothing to review and why: never report that as no bugs. When a PR's diff has another number of
  files than its `files`, say both in the scope line. Leave out lockfiles, snapshots, generated
  files and vendored code.
- **What it should do.** The task file (`.harness/current-task`), else the PR title and body,
  else the commit messages. Note its path or save it next to the diff.
- **Rules.** The CLAUDE.md / AGENTS.md files at the root and in each changed file's folders.
- **Reach, when Ariadne is installed.** `.harness/bin/impact risks` and `.harness/bin/impact
  tests` (exit 3 = not installed; carry on without). Pass what they print to the contracts and
  tests finders.

You coordinate; the subagents read the code. Don't open source files or review the change
yourself (2b has the one exception): everything in the report comes from a finder or a verifier, and your own
context stays small enough to pool their results.

## 2. Finders, all in one message
Split the diff into **slices** by file: up to about 600 changed lines each, a test file with
the source it tests when they fit, at most 3 slices (larger slices past that). Then start, in a
single message, in the foreground (not in the background) so they run at once and return
together, `general-purpose` subagents:
- one **lines** finder per slice;
- one **contracts** finder (values followed across files);
- one **state** finder (siblings, state, concurrency, ownership, money);
- one **claims** finder (the description's claims, tests, edge inputs, project rules).
Give each: its role and the path of `references/finders.md`; base, merge-base and head, and
whether the code is checked out; the diff file; the description's path; the rules files; its
slice (lines finders); what Ariadne printed (contracts, claims); the focus, if any; and, for a
fork, that no code may run. Tell each it is read-only: no edits, no commits, no installs, nothing
posted.

## 2b. Finders from `/code-review` (a level was given)
Instead of section 2, run Claude Code's built-in review with the Skill tool: skill `code-review`,
args `<level> --include-nits --include-pre-existing <target>`. The target is `<merge-base>..<head>`
(for a branch or a merged PR: without it the review picks its own base, and skips untracked files),
or the number of an open PR, followed by `, with a focus on <focus>` when there is one. Pass no other flag: `--fix` and
`--comment` would act on the findings, and `--max-findings` stays set for the user's later
reviews. Wait for its report. Some apps hand you the review's instructions instead: follow them
through to their `ReportFindings` call, the one time you read the code yourself. Such a review may
not have checked its own findings, so take them to section 4 as they are.
- Every finding is a candidate, its nits and pre-existing ones included: left to itself it hides
  both, and it has filed a real double post as a nit. Keep its `path:line`, its wording, its tag,
  and its failure scenario as the Failure line; it was found by `/code-review <level>`.
- If it fails or returns no report, say so and fall back to section 2.

## 3. Pool
Merge the candidates. Two candidates are one when they name the same defect at the same place;
keep the clearer wording and every finder's name. Different defects on one line stay separate.
Save the pooled list as `.harness/hunt/<name>.candidates.md`, one finding per bullet with its
`Quote:` line when the finder gave one, and run `bash <harness scripts dir>/anchor-check.sh --ref
<head> <that file>`.
`no-file`, `no-line` and `quote-mismatch` go to Dropped and no further. `relocated`: use the line
it prints. A candidate with no quote (all of `/code-review`'s) is checked for its file and line
only; its verifier quotes the line. Give each survivor an id, `F1`, `F2` and so on: its proof is
filed under it.

## 4. Verify and prove
Split the survivors into batches of about 8, grouped by file, and start one `general-purpose`
verifier per batch, in one message, in the foreground, with the path of `references/verifier.md`, the same scope
details as the finders, `<name>`, the path of `prove.sh`, its batch with the ids, and how the
project runs its tests (the test script and runner, from the package manifest or README). Each
verifier reads the code to give every finding `real`, `false` or `unclear` and a severity, then
proves each must-fix with `prove.sh` in a scratch copy of its own: a test at the cheapest layer
(unit, integration, the running app) that fails on the head and passes once the fix is applied.
Then each must-fix that a user meets in a flow (a page, an API route, a server action, a job, a
webhook) is reproduced in the running app, started from the scratch copy against local services.
Tell the verifiers how the project starts locally when its README, package scripts, docker
compose or a `run` skill say. Don't review the code yourself while finders or verifiers run: wait
for them.

**Then check the proofs yourself.** A verifier's word is not a proof; the record is.
1. `prove close --name <name>` removes any scratch copy a verifier left.
2. `prove rerun --name <name>` runs every proven one again from its saved patches in new copies.
   Give it time (10 seconds or more each): the longest Bash timeout, or a few ids per call. One
   that does not repeat is not proven: put what it ended in on its Proof line. (A test that needs
   a service its verifier started and stopped ends that way too: say so.)
3. Read each proven one's `test.patch` and `fix.patch` against the code, first what `rerun` says to
   `look at`. No run can see a test that asserts the wrong thing, reads the source instead of
   running it, takes any error for the right one or mocks what the real module doesn't have, nor
   a fix that knows only the test's input or hides the error. A finding with one of those is
   `not proven`, for that reason.
4. `prove status --name <name> --head <head>` is the list the report's Proof lines and Proven
   count come from. A finding called proven that it does not show as `proven` is `not proven`.

## 5. Report
```
## Hunt: <branch or PR #n> · <k> must fix
Scope: <base>..<head>, <files> files, <lines> changed lines; finders: <lines ×n, contracts, state, claims | /code-review <level>>
Reach: <Ariadne's risks, or "Ariadne not installed">

### Must fix
1. <path:line>: <problem as a user of the code meets it>. Fix: <change>
   Quote: `<the line>`
   Failure: <input or state → wrong result>
   Chain: <path:line → path:line → ...>   (only for a finding that crosses files)
   Checked: <real: evidence path:line> · found by <finder(s)>
   Proof: <proven (static | unit | integration | app): the command and the failing assertion | not proven: why, and what would run it>
   App: <reproduced: the steps, what the user saw, and the same steps with the fix | not run: why | not a user flow>
### Should fix
   each with the limit on its harm (the workaround, or the developer-only cap)
### Needs a look (not settled)
   each with what would settle it, and the test for a disproven one
### Nits
### Pre-existing (this change did not add these)
### Dropped
   <finding>: <false: the line that prevents it | no-file | no-line | quote-mismatch>
Proven: <k of the must-fix findings, by layer> · Reproduced in the app: <m of the n in a user flow> · Not checked: <slices or hunks a finder did not reach, boundaries no one could read>

Proofs: .harness/hunt/<name>.proofs/<id>/ (test.patch, fix.patch, both logs) · run them again with `bash <harness scripts dir>/prove.sh rerun --name <name>`

<details><summary>Proof tests</summary> each test in full, with the path it would live at, and the steps of each app-level proof </details>
```
- `real` findings go under the heading their severity names, proven ones first. A must-fix that
  could not be proven stays under Must fix with its reason: no proof is not evidence against it.
- An `unclear` goes under Needs a look, except one with must-fix harm that its verifier traced
  up to one missing fact: that goes under Must fix, marked `unconfirmed: <the missing fact>`,
  unless a proof settled it either way. One proven only on an assumption about what the code is
  meant to do is a question for the author: say which.
- A nit or pre-existing finding its verifier did not re-rate stays under that heading.
- `disproven` (a test that reaches the line passes on the head) goes under Needs a look with
  the test. `false` goes to Dropped with the line that prevents it. Never drop a finding for
  being unlikely: a reachable failure stays at the severity of its harm.
- Name each file by its path from the repository root, as `git diff` names it, in every section
  (`src/lib/actions/voice-profile-lifecycle.ts:621`, not `lifecycle.ts:621`), and keep `Quote:`
  on its own line: the anchor check reads both.
- If no must-fix survives, say so plainly. Don't pad any section.
- The proof tests are the author's to keep: offer to add them to the branch as regression
  tests (`git apply` each test.patch), and add them only when the user says so.

## 6. When the user then asks for the fixes
Now you edit. A `fix.patch` is the smallest change that turned one test green: a start, not a
reviewed fix.
1. Keep the version you start from: `prove snapshot` prints it (`<before>`).
2. Put in each fix with its test. **When a fix calls, moves or shares code that was already there,
   that code gets a new job.** List the kinds of value its new caller can send, from the code that
   writes them, and run each kind through it before you rely on it. Where the old callers need it to
   stay as it is, give the new caller its own version; don't leave the loss in and mention it.
3. Run the project's checks, then **have the fixes rechecked**. You wrote them, so your own reading is
   not the recheck. Start one fresh `general-purpose` subagent, in the foreground, with the path of
   `references/recheck.md`, `<before>`, `<after>` (`prove snapshot` again), `<name>`, the path of
   `prove.sh`, the findings you fixed with their Failure lines, and how the project runs its tests.
4. Fix what it shows with a run, each with a test that failed first: the fix brought it in, so it is
   part of what was asked. If that changed code, recheck once more, with this round's `<before>` and
   the earlier blocks. Two rechecks at most.
5. Commit when that was asked. Then say, per finding: what was fixed, what the recheck found, and what
   is still wrong, each with its failure. A loss you know of is still wrong, never a side note under
   a fixed bug.
