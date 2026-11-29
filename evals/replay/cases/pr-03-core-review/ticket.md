# core: read the team's decision records and list them at every session start

Teams write down the rules they agreed on as decision records (ADRs): in `docs/adr/`, in another
folder of the repo, or in their own tool, such as a Notion database. The harness knows nothing
about them, so a session starts without them, Claude writes code that breaks one, and the
reviewer doesn't check for it. The team owns these records and writes them where it already
does. The harness should read and enforce them, and never write one.

## What to change
- `.harness/records-source` (one line, committed; `.harness/.gitignore` already lets it through)
  says where the records are: a URL, or a folder in the repo. Without it, `docs/adr/` is used.
- Hooks and subagents can't call connectors, so for a URL a new `/records` command runs a new
  `records-sync` agent that copies the records into `.harness/records/`: one `.md` file per
  record (a `# <ID>: <title>` line, then `Status:`, `Tags:` and `Source:` lines, then the body)
  and an `index.md` that it rewrites on every sync. It writes nowhere else, and never to the source.
- core's SessionStart hook (`plugins/core/hooks/scripts/session-start.sh`) lists the records in
  force, as the criteria below say.
- The reviewer agent checks a change against the records that bear on it: breaking an accepted
  record is a blocker, breaking a proposed one is should fix.

## Acceptance criteria
- The source is the first line of `.harness/records-source`. With `://` in it, records are read
  from `.harness/records/`. Otherwise they are read from the folder it names (`decisions/`, say)
  and `docs/adr/` is not read. With no such file, they are read from `docs/adr/`.
- A record is each `*.md` file directly in that folder, taken in file-name order, except
  `index.md`, `README.md` and files whose name starts with `template`. Files may have CRLF line
  ends; nothing printed carries a carriage return.
- Title: the text of the file's first `# ` heading, wherever it is. With none, the file name
  without `.md` and with hyphens as spaces (`012-retry-policy.md` gives `012 retry policy`).
- Status: the first one found, first word only, without case or markup around it. It comes as a
  `Status: <word>` line (`Status: accepted · Date: 2026-01-01`, `Status: superseded by ADR-004`),
  as `status:` in YAML front matter, as a bold list item (`* **Status:** **Accepted**`), or the
  adr-tools way: a `## Status` heading with the status on the next non-blank line (`Accepted`,
  `*Superseded by [7. Use X](0007-use-x.md)*`); a `Status:` line further down then doesn't
  count. No status means accepted. Accepted and proposed records are in force; any other status
  leaves the record out.
- With a record in force the hook prints a section, after a blank line and before
  `## Current task`. Its heading is `## Decision records (<folder>/: <A> accepted, <P> proposed)`,
  with the folder shown as `docs/adr/`, `decisions/` or `.harness/records/` (one closing slash).
  Next is one line saying that these are the team's rules, to follow them, and to read a record
  in full before changing code it covers. That line ends with this sentence:
  `Never edit them: a change of direction is a new record the team writes.`
  Then comes a line per record: `- <title>`, then ` (proposed)` if it is, then ` [<tags>]` if the
  file has a `Tags:` line, then ` (applies to: <value>)` if it has an `Applies to:` line. Examples:
  `## Decision records (docs/adr/: 4 accepted, 1 proposed)`,
  `- ADR-012: One HTTP client (applies to: src/api/**)`,
  `- ADR-015: Cache keys (proposed) [Frontend]`, `- ADR-007: Snake case columns [Backend, Data]`.
  `Applies to:` can be a bold list item too, and its value is kept as written:
  `* **Applies to:** **/*.tsx` gives `(applies to: **/*.tsx)`.
- Budget: a record line over 160 bytes is cut to 160 bytes, the last three being `...` (fewer
  only to keep a UTF-8 character whole). At most 40 record lines, and at most 3000 bytes of
  them, are printed; when records are left over, a last line reads `- and <N> more in <folder>/`.
  The heading counts every record in force, printed or not.
- For a URL source, a note is the section's first line when `.harness/records/index.md` is
  missing: `- The team keeps its decision records at <URL>; not synced yet: run /records.`
  or was last modified more than 7 days ago:
  `- The team keeps its decision records at <URL>; last synced more than a week ago: run /records.`
  With no record in force, the heading (counts optional) and the note are still printed. A copy
  synced within the week gets no note, and `run /records` is not printed.
- With no record in force and no note, the output doesn't mention decision records at all (the
  words `Decision records` don't appear). The hook exits 0 in every case.
- The change has a fixture test under `scripts/tests/`, and the repo's rules in `CLAUDE.md` are
  followed (version bump, `scripts/validate.sh` passes).
