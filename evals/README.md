# Evals

Two tiers. Both compare senna with plain Claude Code, because a harness feature that does not
beat no harness should be deleted, not kept on faith.

| Tier | What runs | What it can show | Command |
|---|---|---|---|
| Light | `claude plugin eval` over `plugins/core/evals/` and `plugins/plan/evals/`: each case three times with the plugin and three times without | Whether a skill or command changes the answer to a prompt it should own, and by how much | `evals/light.sh` |
| Heavy | `evals/replay/run.sh`: merged PRs from this repo, redone from their base commit by headless Claude Code, plain and with senna, graded by the tests the real PR shipped | Whether senna changes the result of real work: resolved or not, cost, time, size of the change | `evals/replay/run.sh --jobs 4` |

Every run in either tier is a model call on your Claude account. Results are written under
`plugins/<plugin>/evals/results/` and `evals/replay/results/`, both ignored by git.

## Light tier
One plugin, loaded alone, in an empty workspace. That tests skills and commands; it does not test
a repo's own context, and it is the wrong tool for hooks. A case is a folder with a `prompt.md`
(what a person would type) and `graders/*.md`. Graders here are deterministic where they can be
(a regex over the reply or a written file, a tool that was or was not called) and use a judge
model only for short replies with a concrete PASS and FAIL rule. A `tool_used: Skill` grader shows
whether the skill fired; Claude Code leaves it out of the score so the two arms stay comparable.

Read the delta, not the score. A case at 1.00 with and 1.00 without says the plugin was not what
made it pass.

```bash
evals/light.sh                       # both plugins, 3 runs per arm
```

```bash
evals/light.sh plan --case 'route*'  # one plugin; other arguments go to `claude plugin eval`
```

Add a case when a skill or command changes, and when a real session shows one misfiring: that
failure is the next case. Tag it `light`. `plugins/core/skills/icm/evals/` holds four older cases
in the same format for `/icm` (tag `icm`); they need a shell grant, so `evals/light.sh` leaves
them out and they run on their own:
`cd plugins/core && claude plugin eval . --tag icm --scaffold --allow-tools Write Edit Bash`.

## Heavy tier: replay
`evals/replay/cases/<id>/` holds a `ticket.md` (the task as someone would file it) and a
`case.env` naming the PR, its base commit, its merge commit and the test files the PR shipped.
A run builds the base commit as a fresh one-commit repository, gives the ticket to
`claude -p`, then puts the PR's own tests into the result and runs them. The tests are never in
the work tree during the run.

```bash
evals/replay/run.sh --self-test      # no model calls: every case must fail on base, pass on merge
```

```bash
evals/replay/run.sh --jobs 4         # 5 cases x 2 arms x 3 runs = 30 sessions
```

```bash
evals/replay/run.sh --cases pr-07-ts-typecheck-config --runs 1   # one case, one run per arm
```

A case may name what its PR's tests assume about the machine (`REQUIRES=` in `case.env`). Two do:
the tests PRs #5 and #6 shipped expect `mkdir` to say "File exists", which GNU and BSD `mkdir` do
and one CI image's does not. Where a requirement is not met the self-test skips the case and says
why, and a real run refuses it, because even the real PR would be graded unresolved there.

What each run records (`runs.jsonl`, summarized in `summary.md`):

| Field | Meaning |
|---|---|
| `resolved` | The PR's own tests pass on the run's result |
| `checks_green` | `scripts/validate.sh` passes on the result as the run left it |
| `cost_usd`, `turns`, `duration_s`, tokens | From the session's own result record |
| `lines_added`, `lines_deleted`, `files_changed` | Size of the run's change; compare with the real PR for scope creep |
| `contaminated` | The run named this checkout, or the plugin copy's version of a file the PR changed, in a tool call. Counted and left out of the resolved figures |

The last row exists because these five cases are senna's own PRs: the plugins the senna arm loads
contain the merged answers. Work trees and the plugin copy are built outside this checkout, and
each transcript is checked for reads of either. Tickets from other repositories do not have this
problem and are the better test; keep them, and their results, outside this repo.

### The test, written down before the first run (2026-11-29)
- **Question:** on this repo's own merged PRs, does senna as it is today resolve more tickets
  than plain Claude Code, or the same number for no more than 1.5 times the cost?
- **Arms:** `plain` (no plugins) and `senna` (this checkout's `core` and `plan`), same model, same
  effort, same ticket, three runs each, five tickets: 30 runs.
- **Senna passes if** it resolves at least as many runs as plain, at a median cost per run of no
  more than 1.5 times plain's. It **wins** if it also resolves at least one more ticket in all
  three runs than plain does.
- **Senna fails if** it resolves fewer runs than plain, or costs more than 1.5 times as much for
  the same result. A failure is a finding to act on, not a number to rerun until it improves.
- **What five tickets cannot show:** a difference smaller than about one ticket. With 15 runs an
  arm, 15 of 15 against 14 of 15 is noise. The run sets a baseline and catches large effects; the
  set grows to 10 and then 20 tickets before a small effect is claimed.
- **Not measured yet:** convention fit and scope judged by a blind grader, and the owner's own
  blind rating of a sample (merge as is, merge after small fixes, reject). The doc this plan comes
  from asks for both. Until they exist, "resolved" means the PR's tests pass, nothing more.

After this baseline, a feature stays only if senna with it beats senna without it on resolved
runs or on the owner's minutes, at no more than 1.5 times the tokens. Re-run on every senna
release and every model change, and add an arm of plain Claude Code at higher effort before
crediting the harness with a gain.
