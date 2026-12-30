---
name: breakdown
description: Break an idea, an approved plan-mode plan, or an approved spec (specs/<slug>) into task files with testable acceptance criteria and requirement IDs
argument-hint: <what you want to build or change | spec slug>
---

Break this work into tasks: $ARGUMENTS

**Team skills first.** If nothing above this line has already given you a "Team skills for this
step" block, and `.harness/team-skills.json` exists, run `.harness/bin/team-skills for-step plan`
(without that file, `team-skills.sh` in the session context's "Harness scripts dir") and load each
skill it lists before you begin. It leaves out any whose files changed since they were approved;
never load a skill straight from the map file. Where a team skill and senna differ on a convention, the team's
wins; senna's guards, review gate and asking before outward actions stay on.

**From a spec:** if the argument names a spec (a slug under `specs/`, or a `spec.md` path), the
spec is the plan. Don't re-plan it:
- If spec.md's Status isn't `approved`, say so (the review hasn't signed off) and ask whether to
  continue anyway.
- If the PRD has requirements a person would notice and `specs/<slug>/tests.md` is missing or its
  Status isn't `approved`, say so and propose `/test-spec <slug>` first (plan plugin); go on only
  if I say to.
- Make one or more tasks per milestone, in milestone order. Each gets `Spec:` (path and milestone)
  and `Requirements:` (that milestone's R-IDs, split across its tasks). The Requirement coverage
  table names the tests for each R-ID; turn them into acceptance criteria tagged with the R-ID.
- With a `tests.md`, each story is an acceptance criterion of the task that finishes it, written
  `Story 2: <title> (R-4)`. A whole visit goes to the last task it needs. The story's block in
  `tests.md` is the exact version: link it, don't copy it. Every story lands in exactly one task.
- Accepted feedback items in `feedback.md` that the spec now addresses are already in the spec;
  don't add them again.
- Before finishing, check every R-ID in each milestone is in some task's `Requirements:` line, and
  list any that aren't.

Tip: for big or fuzzy work, think it through first in Claude Code's built-in plan mode (`/plan`),
then run this command to turn the approved plan into task files. If a plan from this session
already exists, use it as the input instead of re-planning from scratch.

1. Use the task-files skill for format and rules.
2. If the relevant code is unfamiliar, dispatch the **explorer** subagent first (several in
   parallel if the work spans areas, such as the web client and the Go service).
3. Ask me up to 3 clarifying questions **only** if the answers would change the plan. Otherwise
   state your assumptions in the task file.
4. Write the task file(s) in `tasks/`. Split work that's too big for one reviewable PR, and fill in
   `Touches:` so we can tell which tasks are safe to run in parallel worktrees, and `Reuses:` with the
   existing code each part builds on. A task that touches an API call, form or saved data gets
   criteria for its failures too ("The failures to walk" in the api-contracts skill).
5. A task with no spec that adds something a person will use (not a bug fix, refactor or chore)
   gets its test stories before it's built: propose `/test-spec <task file>` (plan plugin).
6. Write the path of the first task to `.harness/current-task`.
7. Finish with a short summary: the tasks, their dependency order, and which can run in parallel. For a
   task with behaviour worth pinning down (approved stories, rules, amounts, permissions, an API), say
   that `/tests-first <task>` can write its tests before the code. Leave that out for a small change.

Don't write implementation code in this command.
