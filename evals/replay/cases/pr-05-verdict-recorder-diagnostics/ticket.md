# core: the verdict recorder fails silently, so a lost review can't be traced

The core plugin's SubagentStop hook (`plugins/core/hooks/scripts/record-verdict.sh`) reads the
`REVIEWED: <path>` and `VERDICT: ...` lines from a critic's or reviewer's final message and writes
the verdict to `.harness/verdicts/`. The review gate (`review-gate.sh`) looks it up there by the
path in `.harness/current-task`.

In one project's worktree, 16 reviewer reports on tasks left one verdict file, under the wrong
task, and the gate kept asking for reviews that had come back. The hook exits 0 with no output on
every path (an empty message, a line it can't parse, a failed write), so nothing showed why. It
turned out that 9 of 12 reports named a ticket or commits on the `REVIEWED:` line, which the gate
can't find.

## What to change
The recorder leaves a short record of each critic or reviewer run in
`.harness/.record-verdict.log`, and keeps the record of the run before it in
`.harness/.record-verdict.prev.log`: who ran, what the hook parsed, where it wrote, and what
happened. How the two lines are parsed and what is written to `.harness/verdicts/` stay as they
are, and the hook still never blocks. The reviewer agent's instructions tell it to write the
exact `.harness/current-task` path on its `REVIEWED:` line, the gate's message tells the session
to brief it that way, and the README's review-gate paragraph says where the records are.

## Acceptance criteria
- A run leaves a record when its `agent_type` is `reviewer`, ends in `:reviewer`, or ends in
  `critic`, and also when any other subagent's final message contains `VERDICT:` or `REVIEWED:`.
  Other runs (`Explore`, or a lens reviewer such as `plan:architecture-reviewer` with neither
  line) leave no record.
- A record is plain text, one `key=value` per line, each key once, with newlines in a value
  turned into spaces. The first line is `time=<UTC timestamp>` and the last is
  `outcome=<what happened>`. It never holds the report's body. Each value is cut to 200
  characters, and the record is at most 4096 bytes with its `outcome` line whole, however long
  the input is.
- It has at least these fields besides those two: `event` (the input's `hook_event_name`),
  `agent_type`, `agent_id`, `env_project_dir` (`CLAUDE_PROJECT_DIR` as given, or `(unset)`) and
  `verdict_line` (the first line of the message that contains `VERDICT:`, as written, also when
  it doesn't parse). Once both lines parse it also has `root` (the project dir:
  `CLAUDE_PROJECT_DIR` as given, or the input's `cwd` when that is unset), `subject` (the path
  parsed from `REVIEWED:`), `subject_is_file` (`yes` or `no`), `current_task` (what
  `.harness/current-task` holds, or `(none)`), `matches_current_task` (`yes` or `no`) and `dest`
  (the verdict file as the hook addresses it, `<root>/.harness/verdicts/<name>`).
- The outcomes are `skipped: last_assistant_message is empty`,
  `skipped: no line starting VERDICT: <word>`, `skipped: no line starting REVIEWED: <path>`,
  `wrote: <the line written to the verdict file>`, and, when the verdict's folder or file can't
  be written, `failed: mkdir: <reason>` or `failed: write: <reason>`, where the reason is the
  system's error text without the path, as in `failed: mkdir: File exists` or
  `failed: write: Permission denied`.
- A verdict whose subject is not the current task is still written under its subject, as today;
  the record shows the mismatch.
- The hook always exits 0 and prints nothing on stderr, a failed verdict write included (today
  that error leaks). One exception: when the record itself can't be saved (`.harness/` is not
  writable), it prints exactly one line on stderr, containing `could not save its diagnostic`,
  and still writes the verdict if it can.
- Concurrent runs never mix: afterwards each of the two files holds one whole record, and no
  temporary file is left in `.harness/`.
- The change has a fixture test under `scripts/tests/`, and the repo's rules in `CLAUDE.md` are
  followed (version bump, `scripts/validate.sh` passes).
