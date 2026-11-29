# Experiment: a routing hint on UserPromptSubmit

**Result (2026-11-29, Claude Code 2.1.332): not shipped.** The route skill's description alone
loaded the skill in 29 of 29 sessions. A hook that injects one line naming the skill loaded it in
27 of 27. There is nothing for the hook to add, so no plugin registers it.

## Why it was tried
The roadmap's gap 8 ("routing that fires") asked for a hook that injects one line naming the
route skill, for feature-shaped prompts only. The evidence behind it was another kit's
measurement (a skill loaded in 58 of 60 sessions with a prompt hook against 0 of 60 on its
description) and one real session in which plan mode walked past senna's router.

## What was measured
`run.sh` starts real headless sessions in a small repo, with read-only tools and three turns, and
counts the sessions in which the `Skill` tool was called for `route`.
- **Arms:** `description` is the plan plugin as it ships. `hint` is a copy with `hook.sh`
  registered on `UserPromptSubmit`.
- **Prompts:** `clean` (a feature that names a new table and endpoint), `messy` (a rambling
  request that ends in "can you build that?"), `terse` ("add stripe webhook support to the
  billing service").
- **Settings:** the default permission mode, plan mode, and `late` (the request is the second
  message of the session, after an unrelated question).
- **Controls, with the hint:** a question, a bug report, a small edit. The hint is silent on all
  three by design.

| Prompt | Setting | Description alone | With the hint |
|---|---|---|---|
| clean | default | 4/4 | 4/4 |
| clean | plan mode | 4/4 | 3/3 |
| messy | default | 4/4 | 4/4 |
| messy | plan mode | 4/4 | 4/4 |
| messy | late | 3/3 | 3/3 |
| terse | default | 4/4 | 3/3 |
| terse | plan mode | 3/3 | 3/3 |
| terse | late | 3/3 | 3/3 |
| **all** | | **29/29** | **27/27** |

Controls with the hint: question 0/3, small edit 0/3 (the route skill stayed out, as it should),
bug report 3/3 (the description routed it; two of the three replies read
`Route: Bug → debugger (reproduce first, as a regression test)` and the third ran out of turns).

65 sessions, $18.08. The first round was stopped early, at 53 of 75 sessions, once every cell
read the same; that is why the cells hold three or four runs, not five.

## What this does and does not show
- On this model and this version, a feature request reaches the router without help: first
  message or second, default mode or plan mode, tidy or not. Each session listed 45 skills, so the
  description was not winning for lack of competition.
- It does not show the description will keep working. The measurement is of one model on one
  day, three or four runs a cell. **Re-run it when the model or Claude Code changes**; if the
  description arm falls short, the hook is here, tested, and one `hooks.json` entry away.
- Bug reports are less settled. In these sessions the router took the bug report every time. In
  the light tier (`claude plugin eval`, permission mode `dontAsk`, fewer skills) the same prompt
  never loads the router: the session reads the code and answers. The hint is silent on bug
  reports by design, and the roadmap lists a bug-investigation skill under "do not build", so
  this is recorded and left: whether bug reports should go through the router at all is the
  owner's call.

## Running it again
```bash
evals/experiments/route-hint/run.sh 3
```

```bash
MODES=late PROMPTS="messy terse" CONTROLS=0 evals/experiments/route-hint/run.sh 3
```
About $0.27 a session when this was written; the full grid at three runs is 63 sessions. The
hook's own rules (which prompts get the line) are pinned by `scripts/tests/route-hint.sh`, which
also fails if a plugin registers the hook.
