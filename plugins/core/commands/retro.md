---
name: retro
description: Capture what this session taught us so the harness gets better over time, and retire rules the model no longer needs
argument-hint: "[replay]"
disable-model-invocation: true
---

Run a short retro on this session. Input: $ARGUMENTS

If the input is `replay`, or session start said the model changed, go to **Replay** below.

1. List every time I corrected you, you had to redo something, a hook blocked or failed you, or
   you discovered something non-obvious about this codebase or stack.
2. For each, write a one-line **rule** phrased as guidance for next time ("Run migrations with
   `make db-migrate`, not `prisma migrate`"), and a scope:
   - `project`: append it to `.harness/learnings.md` as `- YYYY-MM-DD [area] rule (RULE-NNN)`.
     Something a review caught, or a bug that got past review, is `- YYYY-MM-DD [review] <path
     or area>: <the question to ask next time> (RULE-NNN)`, which pr-story reads as a checklist
     item.
   - `global`: append it to `~/.claude/harness/learnings.md` (create the file if missing)

   **Each project rule gets a file**, so that it can be found, moved and one day retired.
   `.harness/bin/rules next-id` (written at session start; without it, `rules.sh` in the
   "Harness scripts dir") prints the id. Write `.harness/rules/<id>.md`:
   ```
   # RULE-012: <a few words>
   Rule: <the rule, one line>
   Added: <YYYY-MM-DD> (retro)
   Enforcer: <the file that carries it, e.g. .harness/learnings.md>
   Status: active
   Prompt: <one line a person would type, to which the rule changes the answer>
   Pass: <a regex the reply matches when the rule was followed>
   Fail: <optional: a regex the reply matches when it was broken>
   ```
   - **Enforcer** is where the rule lives, and that file names the id: the learnings line, a
     `CLAUDE.md` line, a scoped rule file, a skill, a hook (in a comment), a decision record.
   - **The case** is how anyone will later tell whether the rule is still needed. The prompt is
     answered by a model with no tools and no sight of this repo, so put the two lines of
     context it needs into the prompt itself. `Pass` and `Fail` are case-insensitive extended
     regular expressions over the reply; keep them to the words that only a rule-following
     answer has. Where nothing can be asked (a hook that formats files), write
     `Prompt: none: <why>`.
   - Then run `.harness/bin/rules check` and fix what it lists.
3. **Promotion check.** Read the existing learnings. If a rule now appears 2 or more times, or
   caused real damage, propose promoting it:
   - behavior that **must** always happen goes into a **hook** (in the harness repo)
   - how-to knowledge for a stack or workflow goes into a **skill**
   - a project-specific fact goes into the project **CLAUDE.md**
   - a rule for the whole team's code, one a reviewer could spot broken in a diff (often a
     recurring `[review]` line), is a **decision record** for me to propose to the team: draft
     it, but never add it to the team's records yourself

   Draft the exact change, but ask me before editing CLAUDE.md or anything in the harness repo.
   When a rule moves, its file moves with it: change the `Enforcer` line and put the id where
   the rule now lives.
4. **Test audit.** If this session fixed a bug, and the newest `.harness/test-audit-*.md` is
   missing or older than ~3 months, suggest running /test-audit (one line; don't run it).
5. Keep it short. Skip anything that was a one-off.

## Replay
A rule costs context in every session, and a newer model may not need it. Replaying a rule's
case **without** the rule shows whether it does.

1. `.harness/bin/rules list`, then `.harness/bin/rules check`. Fix what check lists first.
2. Tell me how many active rules have a case and what the run costs: each case is a short
   session on my account with no tools (a few cents), at most two a rule. Wait for my OK.
3. `.harness/bin/rules replay`. Each case runs in an empty folder until a run misses:
   - `keep`: a run without the rule missed. The rule still earns its place.
   - `delete?`: every run without the rule passed. This model does it unprompted.
   - `--both` also runs each kept case with the rule in place; `strengthen?` means the rule
     as written does not get the behaviour either. Propose a rewording, or a hook.
4. For each `delete?`, show me the rule, where it lives and the result, and ask. On my yes,
   take its text out of the enforcer, then run `.harness/bin/rules retire <id> "<why>"`, which
   keeps the file as the record. On my no, leave it. A rule whose enforcer is a hook, a guard
   or a decision record is never removed on the strength of a text case: say what the replay
   showed and leave the decision with me. Never delete a rule file.
5. Report in three lines: kept, retired, left for me.
