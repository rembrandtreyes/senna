---
name: task-files
description: Format and rules for task files in tasks/, the unit of work for planning, parallel worktrees, review, and shipping. Use whenever planning work, creating or splitting tasks, updating task status, deciding what can run in parallel, or whenever a task ID (like T-012) or a file in tasks/ is mentioned.
---

# Task files

One task is one reviewable PR (aim for under ~400 changed lines). Task files live in `tasks/`,
named `T-<number>-<slug>.md`. `.harness/current-task` holds the path of the active one.

## Template

```markdown
# T-012: Add rate limiting to the public API

Status: todo            # todo | in-progress | review | done | blocked
Depends on: T-010       # or "none"
Touches: services/api/middleware/*, services/api/config.go
Reuses: services/api/middleware/auth.go:20 key lookup    # existing code to build on; a new file needs a reason
Stack: go
Spec: specs/rate-limits/spec.md, milestone M2      # only for tasks from a spec
Requirements: R-3, R-5                             # the PRD requirement IDs this task delivers

## Goal
One or two sentences: the user-visible outcome, not the implementation.

## Context
Why now, links, constraints, and assumptions made during planning.

## Acceptance criteria
- [ ] Observable and testable: "Requests over 100/min per key get 429 with Retry-After" (R-3)
- [ ] Each criterion maps to at least one test

## Out of scope
- Things a reasonable person might assume are included but aren't

## Verification
`go test ./services/api/...` plus a manual check: `curl ... | grep 429`

## Log
- 2026-09-24 created
```

## Rules
- **Acceptance criteria are the contract.** The reviewer agent grades against them, so write
  them to be checkable by someone who didn't write the code.
- **`Touches:` predicts conflicts.** Two tasks with overlapping `Touches:` shouldn't run in
  parallel worktrees.
- **Cross-stack changes** (for example, a TS client plus a Go service) either get one task per side
  with a contract task first, or one task that lists both stacks (api-contracts skill).
- **Update as you go.** Set `Status: in-progress` when starting, append to `Log` at milestones, and
  set `Status: review` in /send-it. Anything learned that changes the plan goes in `Context`.
- If a task balloons, stop and split it. Don't silently expand scope.
- **Tests can come first.** With `/tests-first`, a separate model writes the task's tests from its
  criteria, the user approves them, and they are locked while the task is built. Then a criterion that
  changes needs the user's approval again, so raise it before you edit the file.

## Tasks from a spec (`Spec:` and `Requirements:`)
- `Requirements:` lists the R-IDs this task delivers, from the spec milestone's list. Every R-ID
  in a milestone belongs to at least one of its tasks.
- Each acceptance criterion ends with the R-ID(s) it proves, e.g. `(R-3)`.
- **Tests cite their R-IDs** in the test name or a comment on the test (`// R-3`,
  `it("returns 429 over the limit (R-3)")`, `def test_limit_429():  # R-3`). The reviewer runs
  `scripts/rid-check.sh <task>` (in the core plugin), which fails the task if a listed R-ID has no
  test among the files the task changed.
- **A test for a story in `tests.md`** keeps the story's number and title as its name, with its R-IDs:
  `Story 2: Sam tries to get Alex's report (R-4)`. The user compares those names with what they
  approved. If building it shows a story is wrong, stop and take it to the user; don't change the
  story or its test to match the code.
- If building it shows the spec is wrong (a contract, data shape, or failure behavior has to
  differ), update spec.md in the same PR and say so in the Log. The spec is a living document.
