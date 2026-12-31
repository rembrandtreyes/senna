---
name: hunt
description: Deep bug hunt on a change, built to miss as few real bugs as possible. Parallel finders read every changed line, follow changed values across files, compare the change with code that does the same job, and check the PR's claims against the code; with a level first (`/hunt xhigh`), Claude Code's /code-review at that level finds the bugs instead. Verifiers check each finding against the code, sort it by harm, prove each must-fix in a scratch copy (a test that fails on the change and passes with the fix, at the cheapest layer that shows it), and reproduce each one a user would meet in the running app. Use when the user types /hunt, asks to "find bugs", "hunt for bugs", "what could break", "deep review", "go through this line by line", "prove these bugs", wants a second look before merging a risky or large change (auth, money, data, migrations, retries), or when /vet passed but they still doubt it. Read-only; it reports and does not fix. /vet stays the review gate; /hunt is the bug search.
argument-hint: [high | xhigh] [base branch | PR number] [focus, e.g. billing]
---

# Hunt

Find the bugs a change adds, as many real ones as possible, each pinned to a line the reader can
check. Input: an optional level (`high`, `xhigh`, or `max` when the user typed it), then a base
branch (default `origin/main`, else `main`) or a PR number, then an optional focus. Without a
level, /hunt's own finders search; with one, `/code-review` at that level does (section 2). Never
edit, commit, post or fix: the output is a report. Fixes come only when the user asks for them after
it, the way section 4 says.

**You set the scope and hand over the rest.** The hunt reads and runs a lot. Done here, all of it would
stay in this session and be paid for again at every later step. So subagents do it, each in a context of
its own: they write what they find to files, and return a line or two. The briefs are in `references/`
next to this file: `finders.md`, `clerk.md`, `verifier.md`, `fixer.md`, `recheck.md`. Don't open them, nor
the files the subagents write, but for the report.

## 1. Scope
`prove` below is `bash <harness scripts dir>/prove.sh`; the scripts dir is in the session context.
`<name>` is the branch under review (never the base) or `pr-<n>`, with `/` written as `__`. Start with `prove begin --name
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
- **What it should do.** The task file (`.harness/current-task`), else the PR title and body, else
  what the user asked for in this session, in their words (all of it: every requirement, and none of
  your own account of how you built it), else the commit messages. Note its path, or save it as
  `.harness/hunt/<name>.asked.md`. Then `Owner decided:` with each approved story or criterion in one line, and any
  choice the user made in this session: a finding against one of these is a question, not a bug to fix.
- **Rules.** The CLAUDE.md / AGENTS.md files at the root and in each changed file's folders.
- **Reach, when Ariadne is installed.** `.harness/bin/impact risks` and `.harness/bin/impact
  tests` (exit 3 = not installed; carry on without).
- **How it runs.** The command for one test file and for all, and how the app starts here with local
  services, from the manifest, the README, docker compose or a `run` skill, and from what you ran
  yourself in this session (the ports, the login a test uses).

Write all of it to `.harness/hunt/<name>.scope.md`: `<name>`; base, merge-base, head, and whether the
code is checked out; whether its code may run; the paths of the diff, the description and the rules
files; the size per file; what Ariadne printed; how tests and the app run; the focus; the paths of
`prove.sh`, `anchor-check.sh` and `references/`. Everyone reads that one file.

## 2. The hunt
**With a level**, first run Claude Code's built-in review here, with the Skill tool: skill
`code-review`, args `<level> --include-nits --include-pre-existing <target>`. The target is `<merge-base>..<head>`
(for a branch or a merged PR: without it the review picks its own base, and skips untracked files),
or the number of an open PR, followed by `, with a focus on <focus>` when there is one. Pass no
other flag: `--fix` and `--comment` would act on the findings, and `--max-findings` stays set for
the user's later reviews. Wait for its report. Some apps hand you the review's instructions instead:
follow them through to their `ReportFindings` call. Save every finding, its nits and pre-existing ones
included (it has filed a real double post as a nit), to `.harness/hunt/<name>.review.md`: its
`path:line`, wording, tag and failure scenario. If it fails or returns no report, say so and go on
without it, as if no level was given.

**Then five steps, all by fresh `general-purpose` subagents in the foreground.** Each prompt is three or
four lines: the path of its brief, its role, the path of the scope file, and the file to write. Never
paste a brief, the diff or another agent's words into one. Start those of one step in a single message,
and don't review the code yourself while they run.
1. **Finders** (`finders.md`; not with a level), each writing `.harness/hunt/<name>.found/<role>.md`. Split
   the diff into slices by file: up to about 600 changed lines each, a test file with the source it
   tests when they fit, at most 3 slices (larger ones past that). One **lines** finder per slice, with
   its list of files (`lines-1`, `lines-2`); one **contracts** finder (values followed across files); one
   **state** finder (siblings, state, concurrency, ownership, money); one **claims** finder (the
   description's claims, scope, tests, edge inputs, project rules).
2. **Pool**: one `clerk.md`, section 1. It merges the candidates into `<name>.candidates.md`, runs the anchor
   check, and returns the batches.
3. **Verify and prove**: one `verifier.md`, sections 1 to 3, per batch, with its ids and
   `<name>.verdicts/<batch>.md`. Each reads the code, gives every finding a verdict and a severity, and proves
   each must-fix in a scratch copy: a test at the cheapest layer that fails on the head and passes once
   the fix is applied. At most 3 at a time.
4. **The running app**: when all of those are done, one `verifier.md`, section 4, with the ids that came back
   `must fix` in a user flow: **with a level**, all of them; **without one**, only those that no integration or app
   test has proven yet, the three most harmful at most, and with none left skip this step (`/send-it` runs
   the app anyway). It starts the app once and reproduces them one after the other. Never
   two of these at a time: each running app takes gigabytes of memory, and a machine that runs
   out kills whatever it likes.
5. **Check and report**: one `clerk.md`, section 2, told whether there was a level (then it runs every proof
   again in a fresh copy). It reads each test and fix against the code, and writes `<name>.report.md`.

## 3. Report
Show the user the report as it came back, and check two things first: `prove status --name
<name> --head <head>` lists as `proven` what the report calls proven, and `prove close --name <name>`
leaves no scratch copy. A finding called proven that `status` does not show so is `not proven`. The
What is under `For the owner` you put to the user as a question, with its options; when nobody is there it stays
in the report and goes in the pull request, unbuilt. The
proof tests are the author's to keep: offer to add them as regression tests, and add them only
when the user says so.

## 4. When the user then asks for the fixes
Not here either: the fixes are written by someone who starts fresh, from the report.
1. Keep the version you start from: `prove snapshot` prints it (`<before>`).
2. Start one fresh `general-purpose` subagent, in the foreground, with the paths of `references/fixer.md`
   and the scope file, the report's path, `<before>`, and the ids to fix: what is under `Must fix`, unless the
   user said otherwise. Never a pre-existing one that the user did not name, and **never one under `For the
   owner`**: "fix every bug" doesn't decide those, and neither do you, also when nobody is there to ask. Give
   ids, not designs: a new page, email, table or setting in your prompt is a feature nobody asked for.
   When it returns, look at what `.harness/bin/fix-scope <before>` prints, send back what has no place, and
   **commit** when the user asked for a commit: a session that is cut off keeps what is committed.
3. **Have the fixes rechecked**, by someone who did not write them: another fresh
   `general-purpose` subagent, in the foreground, with the path of `references/recheck.md`, `<before>`,
   `<after>` (`prove snapshot` again), the scope file, and the findings fixed with their Failure lines.
4. What it shows with a run was brought in by the fix, so it is part of what was asked: send its
   blocks to the fixer (SendMessage; without that tool, a fresh one with the same paths and the
   blocks), and stop there: the final review in `/send-it` reads the whole change again.
   **Unless it returned a `Rethink:` line:** two or more serious new bugs in one part mean that patching it
   makes more. Start a fresh subagent with `references/fixer.md` ("When you are sent to rewrite"), the line,
   the scope file, the report and the blocks. A rewrite is new code, so recheck it once.
5. Read `git diff --stat <before>`: files the report does not name need a reason, or go back. Commit what the
   recheck changed the same way, as a commit of its own. Then say, per finding: what was fixed, what the
   recheck found, what waits for the user's decision, and what is still wrong, each with its failure. A loss you know of is still wrong, never a side note under a fixed bug.
