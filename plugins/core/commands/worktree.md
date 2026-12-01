---
name: worktree
description: Spin up parallel worktrees for independent tasks
argument-hint: <task ids or branch names>
disable-model-invocation: true
---

Create parallel worktrees for: $ARGUMENTS

**Team skills first.** If nothing above this line has already given you a "Team skills for this
step" block, and `.harness/team-skills.json` exists, run `.harness/bin/team-skills for-step build`
(without that file, `team-skills.sh` in the session context's "Harness scripts dir") and load each
skill it lists before you begin. It leaves out any whose files changed since they were approved;
never load a skill straight from the map file. Where a team skill and senna differ on a convention, the team's
wins; senna's guards, review gate and asking before outward actions stay on.

1. For each task, read its task file and check that `Touches:` doesn't overlap another task in
   this batch. Warn me about any overlap before creating anything.
2. For each one, run the harness `worktree.sh <branch>` script. Its path is shown in the session's
   harness context under "Harness scripts dir". Name branches `<type>/<task-id>-<slug>`.
   If it refuses because too many of my pull requests are waiting for me (exit 3), stop there:
   show me its list and create nothing more. Never set `HARNESS_MAX_REVIEWS` yourself; raising
   or turning off the cap is my call.
3. In each new worktree, write the task path to `.harness/current-task`.
4. Print a table of task, worktree path, branch, ports, and the command to start a session there.

Don't start implementing the tasks here.
