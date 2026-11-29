---
name: worktree
description: Spin up parallel worktrees for independent tasks
argument-hint: <task ids or branch names>
---

Create parallel worktrees for: $ARGUMENTS

**Team skills first.** If nothing above this line has already given you a "Team skills for this
step" block, and `.harness/team-skills.json` exists, read it and load every skill whose `step` is
`build` or `all` before you begin: with the Skill tool under its `invoke` name, or by reading
`<path>/SKILL.md` when `invoke` is null. Skip any the session context marks as changed or missing.
Where a team skill and senna differ on a convention, the team's wins; senna's guards, review gate
and asking before outward actions stay on.

1. For each task, read its task file and check that `Touches:` doesn't overlap another task in
   this batch. Warn me about any overlap before creating anything.
2. For each one, run the harness `worktree.sh <branch>` script. Its path is shown in the session's
   harness context under "Harness scripts dir". Name branches `<type>/<task-id>-<slug>`.
3. In each new worktree, write the task path to `.harness/current-task`.
4. Print a table of task, worktree path, branch, ports, and the command to start a session there.

Don't start implementing the tasks here.
