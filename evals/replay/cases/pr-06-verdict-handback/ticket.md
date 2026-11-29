# core: the verdict recorder misses reports that reviewers hand back

The core plugin's SubagentStop hook (`plugins/core/hooks/scripts/record-verdict.sh`) reads the
`REVIEWED:` and `VERDICT:` lines from the hook input's `last_assistant_message` and writes the
verdict that the review gate looks up.

Background reviewers and critics now end with a `SubagentHandback` tool call instead of a final
text message. `last_assistant_message` is then empty, so the hook finds neither line, records
nothing, and the gate keeps asking for reviews that already came back. In one project's worktree
all 22 reviewer runs in a session ended this way, and the only verdict on disk was one written by
hand.

## What to change
When the final message has neither line, take the report from the agent's own transcript: the
message of its `SubagentHandback` call, but only when that call is the agent's last step.
Reviewers are often continued after handing back (one handed back 8 times), and a report on
earlier work must never be recorded against later work. In that case record nothing and let the
gate ask, as it does today.

The transcript is the JSON Lines file that the hook input names in `agent_transcript_path`. The
entries that matter:
- `{"type":"assistant","message":{"content":[...]}}`: the content blocks have `type` `thinking`,
  `text`, or `tool_use` (with `name` and `input`). A hand-back is a `tool_use` block named
  `SubagentHandback`, and the report is its `input.message`.
- `{"type":"user","message":{"content":...}}`: when the content is a non-empty list of
  `tool_result` blocks, the entry holds the results of the agent's own tool calls. Any other
  `user` entry is a prompt sent to the agent, whatever its shape (a string, a list of anything
  else, an empty list, no `message` at all).
- Entries of other types (an `attachment` entry that lists tool names, for one) don't count.

A step is a `tool_use` or `text` block the agent wrote, or a prompt sent to it. Thinking blocks
and tool results are not steps.

## Acceptance criteria
- With an empty final message and a transcript whose last step is a hand-back, the verdict in the
  hand-back's message is recorded exactly as one in a final message would be (the same verdict
  file, the same `wrote: ...` outcome in `.harness/.record-verdict.log`), for any agent type, and
  the review gate then passes. The hook exits 0 and prints nothing on stderr.
- When the transcript holds several hand-backs, only one that is the last step is used.
- The record in `.harness/.record-verdict.log` gains a `message_source` field: `SubagentHandback`
  when the report came from the transcript, `last_assistant_message` otherwise.
- A final message with either line is used as it is today, whatever the transcript holds.
- When anything follows the last hand-back (a prompt, with or without thinking after it, a tool
  call, or text), nothing is taken from the transcript and no verdict is written.
- Whenever a critic's or reviewer's final message is empty and no hand-back is used, the
  record's outcome is this, in place of today's `skipped: last_assistant_message is empty`:
  `skipped: last_assistant_message is empty and the agent didn't end with a SubagentHandback`
- A subagent that is not a critic or reviewer and hands back a report without the two lines
  leaves no record, as it does with such a final message today.
- Transcript lines that are not JSON objects (a bare number, a half-written last line) are
  skipped, and a missing or unreadable transcript is the same as no hand-back. The hook never
  blocks.
- When `.harness/current-task` is missing, the hook prints nothing on stderr (today it prints
  "No such file or directory") and the record still shows `current_task=(none)`.
- The change has a fixture test under `scripts/tests/`, and the repo's rules in `CLAUDE.md` are
  followed (version bump, `scripts/validate.sh` passes).
