# .harness/ should keep itself out of git, with no gitignore step for any project

The harness keeps its state in `<project>/.harness/`: the mode, the current task, handoffs,
verdicts, retry counters, decision logs. To keep that out of git, every project has to append
`templates/gitignore-snippet.txt` to its `.gitignore`, and `plugins/core/scripts/worktree.sh`
writes a second copy of the list into the shared `.git/info/exclude`. A project that skips the
step, or that installs one plugin on its own, gets harness state in `git status`, and every new
state file has to be added to both lists.

## What to change
`.harness/` carries its own `.gitignore`, written by the harness whenever it creates the folder.
It ignores everything in the folder, itself included (as pytest's cache folder does), except
what a project commits on purpose. One shared helper in `shared/common.sh` does this, and every
hook, helper and script that creates something under `.harness/` goes through it. core's
SessionStart hook sets the folder up first, because Claude writes there too. The snippet, the
README step and the `info/exclude` code go away. Deck QA screenshots (`specs/<slug>/deck/qa/`,
written by the plan plugin's `qa.mjs`) were in the snippet too: keep them out of git the same way.

Each plugin carries its own copy of `common.sh` and plugins update separately, so the file is
versioned: an older copy must never rewrite what a newer one wrote.

## Acceptance criteria
- The first line of `.harness/.gitignore` is `# harness .gitignore v<N>: <a note>`. `<N>` is a
  whole number, starting at 1, set in `shared/common.sh` on a line that reads exactly
  `HARNESS_GITIGNORE_V=<N>`. After it come `*` and the exceptions, written as `!checks/`,
  `!checks/**`, `!learnings.md`, `!blocked-commands.txt` and `!records-source` (for a file a
  later change adds).
- With that file, `git status --porcelain --untracked-files=all` shows nothing from `.harness/`
  (not the `.gitignore`, not state files, not subfolders such as `verdicts/`, `decisions/` or
  `publish/`) except files under `checks/` at any depth, `learnings.md`, `blocked-commands.txt`
  and `records-source`. Those can be added without `git add -f`.
- A missing `.harness/.gitignore` is written. One whose first line carries a lower version is
  rewritten. One with the same or a higher version, or without such a first line (a project's
  own file), is left as it is.
- core's SessionStart hook sets the folder up in any git work tree, also when `.harness/` already
  holds state from before this change. Outside a git repo it does not create `.harness/`.
- Nothing depends on that hook having run. In a repo with no `.harness/` yet, each of these on
  its own leaves the `.gitignore` in place and `git status` clean: core's PreCompact hook writing
  `handoff-auto.md`, `stop_may_block` from any plugin's `common.sh` writing its counter, and the
  decision-log plugin's SessionStart hook, before any decision exists.
- `worktree.sh` still writes `.harness/ports.env` and `.harness/mode` in the new worktree, nothing
  shows in that worktree's `git status`, and `.git/info/exclude` is not touched.
- `templates/gitignore-snippet.txt` and what refers to it are gone, and the README says what a
  project may commit from `.harness/`.
- The change has a fixture test under `scripts/tests/`, and the repo's rules in `CLAUDE.md` are
  followed (version bump, `scripts/validate.sh` passes).
