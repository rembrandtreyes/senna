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
(section 2b). Never edit, commit, post or fix: the output is a report.

Finder and verifier briefs are in `references/finders.md` and `references/verifier.md` next to
this file. Subagents read them themselves: pass the absolute path, never paste the briefs.

## 1. Scope
- **Base and head.** A base branch: head is `HEAD` plus uncommitted changes, base is
  `git merge-base <base> HEAD`. A PR number: `gh pr view <n> --json baseRefName,headRefOid`,
  then `git fetch origin <baseRefName> pull/<n>/head`; head is `<headRefOid>` and the code is not
  checked out, so everyone reads files with `git show <head>:<path>`.
- **The diff.** Write `git diff -U5 <merge-base> <head>` (no `<head>` for the working tree) to
  `.harness/hunt/<branch or pr-N, / as __>.diff`; `git diff --numstat` gives the size per file.
  Leave out lockfiles, snapshots, generated files and vendored code.
- **What it should do.** The task file (`.harness/current-task`), else the PR title and body,
  else the commit messages. Note its path or save it next to the diff.
- **Rules.** The CLAUDE.md / AGENTS.md files at the root and in each changed file's folders.
- **Reach, when Ariadne is installed.** `.harness/bin/impact risks` and `.harness/bin/impact
  tests` (exit 3 = not installed; carry on without). Pass what they print to the contracts and
  tests finders.

You coordinate; the subagents read the code. Don't open source files or review the change
yourself at any point: everything in the report comes from a finder or a verifier, and your own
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
slice (lines finders); what Ariadne printed (contracts, claims); and the focus, if any. Tell each
it is read-only: no edits, no commits, no installs, nothing posted.

## 2b. Finders from `/code-review` (a level was given)
Instead of section 2, run Claude Code's built-in review with the Skill tool: skill `code-review`,
args `<level>`, plus the PR number when the target is a PR (with no target it reviews the
checked-out branch against its base). Pass no other flag: `--fix` and `--comment` would act on
the findings, and `--max-findings` stays set for the user's later reviews. Wait for its report.
- Every finding it does not tag as a nit or pre-existing is a candidate: keep its `path:line`,
  its wording, and its failure scenario as the Failure line; it was found by `/code-review
  <level>`.
- Its nits and pre-existing findings go to the report's Nits and Pre-existing sections as it
  wrote them, marked `(from /code-review, not checked)`. Verifiers don't spend time on them.
- If it fails or returns no report, say so and fall back to section 2.

## 3. Pool
Merge the candidates. Two candidates are one when they name the same defect at the same place;
keep the clearer wording and every finder's name. Different defects on one line stay separate.
Save the pooled list as `.harness/hunt/<name>.candidates.md`, one finding per bullet with its
`Quote:` line when the finder gave one, and run `bash <harness scripts dir>/anchor-check.sh <that
file>` (`--ref <head>` when not checked out; the scripts dir is in the session context).
`no-file`, `no-line` and `quote-mismatch` go to Dropped and no further. `relocated`: use the line
it prints. A candidate with no quote (all of `/code-review`'s) is checked for its file and line
only; its verifier quotes the line.

## 4. Verify and prove
Split the survivors into batches of about 8, grouped by file, and start one `general-purpose`
verifier per batch, in one message, in the foreground, with the path of `references/verifier.md`, the same scope
details as the finders, its batch number and its batch, and how the project runs its tests (the
test script and runner, from the package manifest or README). Each verifier reads the code to
give every finding `real`, `false` or `unclear` and a severity, then proves each must-fix by
running it in a scratch copy of its own: a failing test at the cheapest layer (unit,
integration, the running app) that passes once the fix is applied. Then each must-fix that a
user meets in a flow (a page, an API route, a server action, a job, a webhook) is reproduced in
the running app, started from the scratch copy against local services. Tell the verifiers how
the project starts locally when its README, package scripts, docker compose or a `run` skill
say. Don't review the code yourself while finders or verifiers run: wait for them.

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
   Proof: <proven (unit | integration | app): the command and the failing assertion | not proven: why, and what would run it>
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

<details><summary>Proof tests</summary> each test in full, with the path it would live at, and the steps of each app-level proof </details>
```
- `real` findings go under the heading their severity names, proven ones first. A must-fix that
  could not be proven stays under Must fix with its reason: no proof is not evidence against it.
- An `unclear` goes under Needs a look, except one with must-fix harm that its verifier traced
  up to one missing fact: that goes under Must fix, marked `unconfirmed: <the missing fact>`,
  unless a proof settled it either way.
- `disproven` (a test that reaches the line passes on the head) goes under Needs a look with
  the test. `false` goes to Dropped with the line that prevents it. Never drop a finding for
  being unlikely: a reachable failure stays at the severity of its harm.
- Name each file by its path from the repository root, as `git diff` names it, in every section
  (`src/lib/actions/voice-profile-lifecycle.ts:621`, not `lifecycle.ts:621`), and keep `Quote:`
  on its own line: the anchor check reads both.
- If no must-fix survives, say so plainly. Don't pad any section.
- The proof tests are the author's to keep: offer to add them to the branch as regression
  tests, and add them only when the user says so.
