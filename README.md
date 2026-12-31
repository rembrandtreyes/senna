<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/banner-dark.svg">
    <img alt="senna: no one codes alone in the Mist" src="assets/banner-light.svg" width="100%">
  </picture>
</p>

<p align="center">
  <b>A Claude Code harness of hooks, agents, and skills, packaged as a plugin marketplace.</b><br>
  Every project gets the same guardrails, checks, and workflow, and improvements land everywhere at once.
</p>

<p align="center">
  <a href="#install"><img alt="Claude Code plugin marketplace" src="https://img.shields.io/badge/Claude_Code-plugin_marketplace-17a387?style=flat-square&labelColor=0b2c28"></a>
  <a href="#the-plugins"><img alt="8 plugins" src="https://img.shields.io/badge/plugins-8-17a387?style=flat-square&labelColor=0b2c28"></a>
  <a href="#maintaining"><img alt="Portable bash 3.2+" src="https://img.shields.io/badge/bash-3.2%2B_portable-17a387?style=flat-square&labelColor=0b2c28"></a>
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-17a387?style=flat-square&labelColor=0b2c28"></a>
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#what-it-does">What it does</a> ·
  <a href="#the-path-through-the-mist">The path</a> ·
  <a href="#modes">Modes</a> ·
  <a href="#make-it-yours">Make it yours</a> ·
  <a href="#maintaining">Maintaining</a>
</p>

<br>

<p align="center">
  <i>"No one fights alone in the Mist."</i><br>
  <sub>— Senna, the Redeemer</sub>
</p>

<br>

Working with a coding agent is a walk through fog. You can't always see what changed, whether
the tests ran, or whether anyone checked the work before it shipped. **senna** walks through it
with you, so you never ship alone.

## What it does

- **Guardrails** stop force pushes, pushes to protected branches, destructive deletes, discarded
  work, `curl | sh`, and reads of secrets before they run, in Claude's own commands and in the
  ones a skill injects as it loads. They fail closed: a guard that crashes, times out, has no
  `jq`, or meets a rule it can't read blocks the call instead of letting it through.
- **A contract before code.** A change that touches an API call, a server action, a form or saved data starts
  with the `api-contracts` skill, on a plain request too: the schemas both sides check at runtime,
  every way each call can fail and what the user and their data see of it, which copy wins, and a
  failing test for each. The plan names the code it reuses and gives a reason for each new file.
- **Edit hooks** format and lint every file the moment it's written, in under two seconds.
- **Stop hooks** run typecheck, build, and tests before Claude stops, only for the languages
  that changed. A test, type or lint error that was there before the change is shown, not sent back
  to be fixed: `.harness/bin/new-failures -- <command>` tells the two apart.
- **Review gates** keep a PRD, spec, or task from being marked done without a passing critic or
  reviewer verdict. For a task, a pass counts only with evidence that the change was run and
  seen working on the code as it is now.
- **Baselines that only tighten** keep a change from going green by lowering the bar. A Stop
  hook counts, in the files the change touches, the comments that switch a check off
  (`eslint-disable`, `@ts-ignore`, `# noqa`, `//nolint`, `#[allow(...)]` and their like),
  skipped and focused tests, test cases and test files, against the commit where the branch
  left its mainline branch. More of the first three, or fewer of the last two, and Claude is
  asked once to put it right. Keeping one takes your yes, which is stored for that branch and
  file and only ever shrinks. `/send-it` runs the same check, and your project's mutation tool on the
  changed files if it has one.
- **`/worktree`** gives each task its own worktree, ports, env, and deps, so parallel agents
  never collide.
- **PR stories** explain each change to its reviewer: the problem, the decisions and what they
  beat, and evidence for every claim. `/send-it` has the reviewer check each claim against the code,
  and the decision log records each choice as it's made, so the why outlives the session.
- **`/vet`** reviews a PR or branch in one report: its story, bugs and tests, the team's
  decision records (read where the team keeps them, such as Notion, and listed at every session
  start), and whether the code follows what its dependencies' docs say today, for the versions
  it uses and the latest ones.
- **`/hunt`** is the bug search, where `/vet` is the gate. Parallel finders read every changed
  line, follow each changed value across files to its callers and callees, compare the change
  with code that already does the same job, and hold the PR's claims against the code. Then
  verifiers prove each must-fix by running it in a scratch copy: a test at the cheapest layer
  (unit, integration, or the running app) that fails on the change, passes with the fix, and
  fails again without it. A script (`prove.sh`) does the runs and files both patches and the
  logs, and `/hunt` repeats every proof in a fresh copy before it reports it as proven. The
  review covers uncommitted and untracked files, and a PR that is already merged; code from a fork
  is not run without your yes. The tests come back in the report for the author to keep, and each
  must-fix a user would meet (a page, an API route, a job) is also reproduced in the running app,
  one copy of it at a time, against local services. The work is done by subagents that write to
  files in `.harness/hunt/`, so a hunt adds little to the session it runs in. When you then ask for the
  fixes, one fresh subagent makes them, in the change's own code, and another rechecks them before
  they count: nobody has read that code yet, and a fix often gives old code a new job. When the recheck
  finds several serious new bugs in one part, that part is rewritten simpler instead of patched again. `/hunt xhigh` lets `/code-review xhigh` find the bugs and keeps the proof. On 15
  held-out cases `/hunt` flagged all 12 planted bugs, as did gstack's `/review` and
  `/code-review xhigh`, at several times their cost. Its edge is the proof: 33 of its 42
  must-fix findings came with a failing test (evals/README.md, "Review benchmark 2"). On seven
  more, every proof held when someone else rebuilt it from the report, 26 of 26, and none of its
  must-fix findings was false ("Proof test"). On 15
  newer cases `/hunt xhigh` flagged 12 of 12, and `/code-review xhigh` and `high` 11 each, at
  a fraction of the cost ("Review benchmark 4"). So use `/code-review high` for a quick look
  and `/hunt xhigh` for a risky change. In a headless `claude -p` run, set
  `CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0`: otherwise Claude Code can stop the verifiers
  before the report is written.
- **Review that is proven, and sized to the risk.** The reviewer gives every blocker about
  behaviour a `Repro:` command it ran and saw fail; `/vet` runs each one again and drops a
  blocker whose command passes. A change that touches auth, payments, migrations, CI or agent
  settings (or a path your project lists) gets the full set of reviewers, and its PASS counts
  only for the version that was reviewed, down to the indentation; any other change gets one
  reviewer.
- **`/adopt`** brings a team's own skills into senna's steps without copying them. It finds the
  skills a repo already has (`.claude/skills`, `.agents/skills`, a team plugin), shows what each
  would run, proposes a step for each (plan, build, verify, review, ship), and records only the
  ones you approve, each pinned to a hash of its files. From then on each step is handed its
  skills to load first, the team's conventions win where the two differ, a skill whose
  files changed is not trusted until you re-approve it, and a gate asks once if a step finished
  without its skill. The map stays on your machine (`.harness/team-skills.json`, never
  committed). senna's guards and review gate stay on whatever a skill says.
- **Rules have a life.** `/retro` keeps each rule it learns with the file that enforces it
  and a one-line case that shows what the rule changes. When the model changes, session start
  says so, and `/retro replay` asks each case again without its rule: a rule the new model
  follows unprompted is proposed for deletion, and you decide. Rules stop piling up.
- **`/icm`** audits how a repo feeds context to Claude, the first thing to run in a repo you
  just joined: what loads every session, what loads per folder, rules that silently never load
  (paths written from the wrong folder, AGENTS.md nothing imports), and what costs too much.
  Then it sets the context up in layers, local-only until you promote it to a change the team
  reviews. Built on the Interpretable Context Methodology paper, with checks the paper only
  proposed (stale stage outputs, measured budgets).
- **The supply-chain lock** keeps a change to what can run from going unseen. `/icm audit`
  lists every plugin enabled for the project, skill outside a plugin, MCP server, settings hook
  and extra marketplace, with what each can execute and anything worth a second look (an
  unpinned `npx` package, a marketplace that follows a branch, hooks that arrive with the repo).
  Once you have looked, it pins the lot by hash in `.harness/supply-lock.json` (local, never
  committed, no secret values). Session start then tells Claude when something is not what was
  locked. It is an inventory, not a scanner: it cannot tell a safe script from a harmful one.
- **`/retro`** turns each session's lessons into hooks and skills. Anything that goes wrong twice
  becomes a rule, so the harness gets stronger with every project.

Around those: session context at startup, handoffs that survive a restart, explorer, reviewer,
and debugger agents, and an optional phone alert when Claude needs you.

## The plugins

| Plugin | For | What it brings |
|---|---|---|
| `core` | every project | session context, guardrails, review gates, handoffs, the retro loop, decision records; explorer, reviewer, best-practices, records-sync, and debugger agents; the API contracts skill; `/breakdown` `/worktree` `/send-it` `/vet` `/hunt` `/pr-bot` `/poc` `/tests-first` `/qa` `/records` `/handoff` `/retro` `/test-audit` `/icm` `/adopt` |
| `plan` | features, projects | intake router, `/prd`, `/spec` with competing designs, reviewer lenses, `/present` review decks, `/debrief`, `/test-spec` stories you approve before the build; requirement IDs traced from PRD to story to task to test |
| `lang-ts` | React, Next, Expo | format + lint on edit, typecheck (+ tests) on stop |
| `lang-go` | Go | gofmt on edit, build + vet (+ tests) on stop |
| `lang-rust` | Rust | rustfmt on edit, clippy (+ tests) on stop, perf workflow skill |
| `ops` | services | security-auditor agent, `/triage` via Sentry MCP (the event is read by a read-only error-reader agent) |
| `pr-story` | pull requests (opt-in) | PR descriptions and reviews told as a story, with evidence for every claim; author and reviewer modes, per-change checklists, and a facts script for size, tags, and refs |
| `decision-log` | any branch (opt-in) | each decision in its own file as it's settled, reloaded every session and after compaction; a check at each stop for one that wasn't logged (about 3s); `/decide` |
| `lang-template` | other stacks | copy it to add Python, Java, Kotlin, Swift... (not listed in the marketplace) |

## Install

You need Claude Code 2.1.332 or later (`core` declares it in its manifest), `git`, `jq`, and
`bash`. Without `jq` the two guards block every call they would have checked and the other hooks
skip with a warning. `gh`, `lsof`, and your usual toolchains (`node`, `go`, `cargo`) are optional.

In Claude Code, once per machine:

```
/plugin marketplace add rembrandtreyes/senna
/plugin install core@senna
/plugin install plan@senna
/plugin install lang-ts@senna
```

> [!NOTE]
> Installed plugins are a cached copy, and auto-update is off unless you turn it on. After harness
> changes are pushed, run `/plugin`, open the **Marketplaces** tab, select `senna` (auto-update is
> here too) and choose **Update marketplace**, then run `/reload-plugins`. In a shell it takes two
> steps, since the first only refreshes the list: `claude plugin marketplace update senna`, then
> `claude plugin update core@senna`, and the same for each other plugin you installed.
> `claude plugin list` shows the versions you have.
>
> Installed under the old name `my-harness`? Run `/plugin marketplace remove my-harness`, then the
> four commands above.

Then set up your machine and each project:

1. **Global:** copy `templates/global-CLAUDE.md` to `~/.claude/CLAUDE.md` and make it yours.
2. **Per project:**
   - copy `templates/project-settings.json` to `<project>/.claude/settings.json` and turn on the
     language plugins that project uses (and `plan` if it uses the planning pipeline, and
     `pr-story` or `decision-log` if you want them). Commit it, and the plugins install
     automatically for anyone who trusts the repo.
   - copy `templates/project-CLAUDE.md` to `<project>/CLAUDE.md` and fill it in
   - `mkdir tasks`
   - if the team keeps decision records, put where in `.harness/records-source` (a URL, such as a
     Notion database, or a folder in the repo) and commit it; for a URL, `/records` keeps a
     read-only copy in `.harness/records/`

The harness keeps its state in `.harness/`, which it creates with its own `.gitignore`: nothing
there shows in `git status`, and no project needs ignore rules. A project commits only what it
adds on purpose: `checks/`, `learnings.md`, `rules/`, `blocked-commands.txt`, and `records-source`.

Forking it? Change the repo in `templates/project-settings.json` and the author names.

## The path through the Mist

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/path-dark.svg">
    <img alt="/route sends a feature or project through /prd, /spec, and /present, or a small task straight to /breakdown; both continue through /worktree, /send-it, and /retro, and every lesson loops back as a hook or a skill" src="assets/path-light.svg" width="100%">
  </picture>
</p>

```
/route            classify the request: bug → debugger, small task → /breakdown, feature → /prd
                  (or /spec, when the team already has a PRD)
/prd              requirements interview → specs/<slug>/prd.md, gated by the prd-critic
/spec             2–3 rival designs in parallel → spec.md + ADRs, gated by the spec-critic
/spec <PRD>       the same from a PRD your team already wrote (a file, a link, pasted text): it is
                  imported with requirement IDs traced to the source, and never edited
/poc <slug>       one to three rival prototypes for a design question that reading can't answer, measured
                  with one yardstick; you pick (see "Rival prototypes")
/present          review deck for humans; /design-review and /debrief close the loop
/test-spec        what gets tested, as short stories you approve, each with an exact version the
                  agents build from → tests.md, gated by the test-spec-critic
/breakdown <idea> explorer agents map the code, then task files in tasks/ with acceptance criteria
/tests-first T-3  a model that won't build the task writes its tests; you approve them, and they are
                  locked while it is built, some of them hidden (see "Tests before code")
/worktree T-3 T-4 one worktree per independent task (unique ports, env copied, deps installed)
  ...implement... api-contracts first (schemas, failures, a failing test for each); hooks format and
                  lint every edit and verify at every stop
/qa               the app from before the change and from after it, taken through the same steps, with
                  pictures side by side (see "Proof from the running app")
/send-it          checks, one fresh reviewer of the whole change that is told nothing of earlier findings
                  (+ the security-auditor on risky changes), fix blockers, run what goes out and file the
                  evidence, open a draft PR with what needs your decision, hand it to /steward
/vet 42           review a PR (or a branch): story, bugs, decision records, current practice
/hunt             deep bug search on a branch or PR; each must-fix proven by a failing test
/hunt xhigh       the same proof, with /code-review xhigh finding the bugs; user-facing ones
                  are also reproduced in the running app
/pr-bot           quality review or bug investigation on a PR: a script decides the steps, a second
                  model checks the first (see "Pull request bots")
/handoff          before stopping mid-task (loaded automatically next session)
/retro            capture lessons; anything recurring becomes a skill or a hook
/test-audit       quarterly: classify recent fix commits by the test layer that would have caught them
/adopt            map a team's own skills to these steps, each with your yes; nothing is copied
/icm              audit a repo's agent context by layer (what loads every session, per folder, per
                  rule), then set it up local-first and promote it when it's proven
/icm learn        rank what reviewers keep correcting and check each rule reaches Claude where needed
```

`/send-it` was `/ship` until Claude Code 2.1.330 took that name for its own command. Claude
Code's `/ship` and `/steward` are untouched; `scripts/validate.sh` now fails if a senna command
or skill takes a built-in's name. That check also found plan's `/feedback`, which ran Claude Code's
feedback dialog; it is now `/debrief`. Its ledger file is still `feedback.md`.

The full planning design is in [docs/planning-pipeline.md](docs/planning-pipeline.md).

## Modes

| Mode | Set by | Edit hooks | Stop hooks | Extra guards |
|---|---|---|---|---|
| `interactive` (default) | nothing | format + lint | typecheck/build only, blocks once | — |
| `parallel` | `worktree.sh` writes `.harness/mode` | same | + tests, up to 3 retries | progress log, no push from main, no publish/sudo, draft PRs only (no `gh pr ready` or merge) |
| `auto` | `HARNESS_MODE=auto claude`, or the unattended settings template | same | + tests, up to 3 retries | same as parallel |

Stop hooks only run for languages whose files actually changed, so a TS-only change never waits
on `cargo test`. When a type check or a test run (TypeScript, `go test`) fails, core runs the same command on
the code from before the change and compares the failures by name: only new ones block, and you are told of
the others. The old code's run is kept for the day in `.harness/.base-runs/`; without core, or when there is
nothing to compare with, every failure blocks. In every mode they also ask once when source files changed and no test did
(skipped in projects with no tests yet; `HARNESS_TEST_NUDGE=off` turns it off), and Claude either
adds a test or says why none is needed. Once the retry budget is spent, the harness hands control
back to you instead of looping. Tune it with `HARNESS_MAX_STOP_RETRIES`,
`HARNESS_GO_TEST_FLAGS=-race`, and `HARNESS_CLIPPY_FLAGS="-D warnings"`.

**Review gates.** Critics and the reviewer end their output with `REVIEWED: <path>` and
`VERDICT: ...` (in a final message or a background hand-back), and a SubagentStop hook records
each verdict in `.harness/verdicts/` with a hash of what was reviewed. Stop hooks then block once
(per version) when a step finished without its check: a PRD or spec marked `in review` or
`approved` with no critic PASS for its current content (plan), or a task marked `review` or `done`
with no reviewer verdict (core). For a task, a reviewer's PASS counts only with **evidence**:
`/send-it` runs the change (Claude Code's `run` skill, or by hand: `/verify` runs only when you type it) and files what it saw
with `.harness/bin/evidence record` (an entry point to `evidence.sh` that SessionStart writes for
the project) under `.harness/evidence/<tree-hash>/`. The hash is of the work tree's
content without the task file, so a commit keeps evidence fresh and a code change makes it
stale; with none, or only stale evidence, the gate treats the pass as no verdict and asks for
the run (`record SKIPPED "<why>"` where there is nothing to run). Turn them off with
`HARNESS_STEP_GATE=off` / `HARNESS_REVIEW_GATE=off`, or the evidence part alone with
`HARNESS_EVIDENCE_GATE=off`. When a gate can't find a verdict you saw
come back, read `.harness/.record-verdict.log` (and `.record-verdict.prev.log`, the run before):
each critic or reviewer run leaves a short record there of what the hook parsed, where it wrote,
or why it didn't.

**Rule lifecycle.** Each project rule is a file, `.harness/rules/RULE-NNN.md` (committable,
like `learnings.md`): the rule, its `Enforcer` (the learnings line, `CLAUDE.md` line, scoped
rule, skill, hook or decision record that carries it, and names its id), and a case: a
`Prompt` someone would type, and `Pass` / `Fail` patterns over the reply. `/retro` writes the
file with each new rule and moves it when a rule is promoted; `/icm learn` writes one for each
instruction it proposes. `.harness/bin/rules check` lists what is out of step (an enforcer
that is gone or no longer mentions the rule, a case that cannot run), and `list` shows every
rule with its last replay.
`.harness/bin/rules replay` is the paid part: each case runs in an empty folder with no tools,
skills or MCP servers (a few cents a run), on the model your sessions here run, without the
rule, up to twice, stopping at the first miss. Every run passing is `delete?`; a miss is
`keep`; `--both` also tries the case with the rule in place, and a rule that fails even then is
`strengthen?`. It writes a `Replayed:` line in each file and deletes nothing: `/retro replay`
asks you about each proposal, takes the text out of the enforcer on your yes, and marks the
file retired. Because the case runs with no sight of your repo, a rule about your project's
own names is always kept; what gets proposed is the general guidance a newer model no longer
needs. The SessionStart hook is not told the model, so it reads it from the project's last
transcript: the notice that the model changed comes one session late, once per model.

**Risk tiers and proven blockers.** `.harness/bin/risk-tier` (core's `scripts/risk-tier.sh`)
answers `tier: high`, with the category and paths, or `tier: standard`. It reads the whole
change, anywhere in the repository, with paths from the repository root. The list is five sets
of name patterns: auth (sign-in, passwords, sessions, tokens, secrets, permissions, `.env`
files), payments, migrations, CI, and agents (`.claude/settings*.json`, `.claude/hooks/`,
`.mcp.json`, `hooks/hooks.json`, hook scripts, `.claude-plugin/`). It matches names, not what a
file does. Your project adds to it or takes paths off it in `.harness/checks/risk-paths.txt`,
one `<category>: <regex>` or `not: <regex>` per line (case-insensitive):
- a category line counts as soon as it is written;
- a `not:` line counts only once the list is committed on the branch the change left, so a
  change cannot exempt itself (the answer says when one is not in force yet);
- a line it cannot read makes the answer high;
- a change to a file under `.harness/checks/`, or to `.harness/blocked-commands.txt`, is
  always high: a tracked one that differs from the base, or an untracked one written since the
  session started (one that was there before is your own setup).

In the middle of a merge or rebase it has nothing to measure and says so (exit 3); the review
gate does not ask then.

**What a change reaches, with Ariadne.** senna does not need
[Ariadne](https://github.com/rembrandtreyes/ariadne), but uses it when `ariadne` is on your PATH
(or `ARIADNE_BIN` names it). `.harness/bin/impact` (core's `scripts/impact.sh`) asks
`ariadne check` about the change in the work tree, and keeps each report under
`.harness/impact/` until the code changes. Ariadne's index, `.ariadne.db`, goes in the clone's
own `.git/info/exclude` unless something already ignores it, so it never counts as part of the
change. Two things use it:
- `/send-it` runs `impact tests` first, and runs only the test files it lists: those a chain of
  calls reaches, then those that import a changed file. Typecheck and lint still run whole, and
  CI still runs every test. Without Ariadne, or when it lists nothing, the whole suite runs as
  before.
- `risk-tier` adds three things to the path list: a BLOCK finding (`blocked`), a widely called
  file no test reaches (`file-risk`), and a function with 10 or more callers outside the change
  that are not tests (`reach`). A changed signature is not counted, since in typed code the
  compiler already rejects a caller that no longer fits.

The review gate has seconds, so it reads a kept report and never runs Ariadne
(`HARNESS_ARIADNE=cached`). `HARNESS_ARIADNE=off` turns all of it off, and
`HARNESS_ARIADNE_TIMEOUT` (default 600 seconds) bounds a run.

On 50 merged pull requests from two TypeScript repositories, Ariadne's list held 91% of the
test files each PR changed, and a typical PR selected about 5% of the test files. Measured offline,
with each PR's non-test changes applied to its base.

`/vet` and `/send-it` dispatch the reviewer alone on the standard tier. On the high one `/vet` adds
best-practices and the security-auditor (`/vet full` forces it); `/send-it` adds the security-auditor, and
best-practices only when the change adds a dependency or moves a version.

**Findings must point at code that is there.** The reviewer names one location for each blocker
and should-fix (`path:line` from the repository root), and quotes that line exactly. Before
anything is fixed or reported, core's `scripts/anchor-check.sh` checks each finding against the
code (with `--ref <head>` for a PR that isn't checked out):
- the file exists (a bare `route.ts` is matched against the ends of the repository's paths);
- the line is in it;
- the quote is on that line, or within 3 lines of it.

When the quote is in the file but elsewhere, the finding is kept as `relocated` and read at the
line that has the quote: reviewers get line numbers wrong more often than they invent code.
A finding whose file is not there, or whose quote is nowhere in the file (`no-file`, `no-line`,
`quote-mismatch`), is not acted on:
- `/vet` lists it under Dropped;
- `/send-it` sends it back to the reviewer.

A finding with no quote is kept and marked `no-quote`. This is the cheap, mechanical check
against invented findings. Proven blockers (`Repro:`) are the expensive one.
The verdict recorder stores an id of the change with each verdict on code: a hash of which
files the change touches, from where the branch left its mainline branch, and what each now
holds. Like `git patch-id` it does not move when the change is committed, amended or squashed;
unlike it, it moves on an indentation-only edit, which changes what Python and YAML do. The review
gate uses it two ways: a FIX FIRST followed by a commit or a rebase of the same change is not
read as "the code has changed since", and a PASS on a high-tier change that was edited
afterwards is asked to be reviewed again, once per version. A PASS on a standard change still
stands through later edits (only the evidence has to be fresh). On a mainline branch with
nothing unpushed, or with no remote, there is no change to measure after a commit, so neither
rule applies there.
The reviewer's `Repro:` commands only read and run. `/vet` reruns each when the code is
checked out: a blocker whose command passes moves to Should fix as unconfirmed, and one that
would install, delete, push or reach the network is left for you.

**Repeated code.** `.harness/bin/tidy` (core's `scripts/tidy.sh`) lists what a change repeats, from its own code
or from the project's (blocks of 50 tokens and 5 lines or more, or 36 tokens when the change wrote both; tests
and generated files left out), with what to do about each,
the JavaScript and TypeScript exports and files it adds that nothing uses, and the functions it adds with
more than 20 paths through them, by the project's own eslint. Session start tells Claude to run it before
a commit, `/send-it` runs it with the other checks, and so does the subagent that fixes what `/hunt` found. It never blocks.
That ten files of the project have a block is no reason for an eleventh: what stays needs another reason.

**Fixes that only fix.** The request and its approved stories are yours. A finding that asks for something
else, or that can only be cured with something the request doesn't name (a page, an email, a table, a
setting, a dependency), is a question for you: `/hunt` lists it under "For the owner", the reviewer does the
same, `/send-it` puts it in the pull request under "Needs your decision", and nobody builds it.
`.harness/bin/fix-scope <commit>` (core's `scripts/fix-scope.sh`) checks that without a model: it lists the pages,
routes, migrations, emails, files, settings and dependencies that the fixes since that commit added, the
tests from before them that they rewrote, and fixes that are large beside the change itself.

**Baselines.** The baselines gate (core, Stop) asks `scripts/baselines.sh check` what the change
did to five counts: suppression comments, skipped tests, focused tests, test cases and test
files, anywhere in the repository. It reads only the files the change touches, on both sides,
so the cost follows the size of the change: about 0.15 s for an ordinary one, under a second
for a few thousand files. The other side is read from git, not stored: the commit where the
branch left its nearest mainline branch (the remote's default branch, `origin/main`,
`origin/master`, `origin/develop`, `main`, `master` or `develop`, whichever fork point is
closest; `HARNESS_BASELINE_REF` names another). A branch that merely merged this one, as a
staging branch does, is not where it started. What is merged is the floor.
The gate asks a session only about what the session did. Session start has
`baselines.sh mark` record how the work tree stands: the commit that is checked out, and each
file that differs from it with what it counts for. The gate measures against that record
(`check --session`), so work you had lying about, and whatever earlier commits did for better
or worse, is not the session's: a test it deletes is asked about even when last week's commit
added two. What came in from elsewhere since then is taken off again: what a pull, a merge of
the mainline or a rebase onto it brought, what the branch's upstream brought, and what a
branch merged in here brought. Commits made in this checkout during the session are never
taken off (HEAD's reflog names them), so a session that pushes to the mainline still answers
for them. On another branch that was there before, the measure is from where that branch
stood. Not told apart, and so asked about once: someone else's commits replayed by a rebase
or a cherry-pick done here. Work that reached the mainline through a squash merge and came
back by a pull in the same session reads as the mainline's.
A new session starts from where things stand, unless the gate still owes an ask: a turn that
was cut off before the gate could look, or a set of lines the retry budget let go.
Nothing is measured while a merge, rebase or cherry-pick is stopped half way, and on a
mainline branch with nothing unpushed only uncommitted changes count. `/send-it` runs the
plain check, which looks at the whole change. A branch stacked on someone else's, or continued
after a squash merge without a rebase, is still measured from where it left the mainline; name
the base with `HARNESS_BASELINE_REF`.
When a count is worse, the gate blocks once per branch and set of lines and says which files;
Claude fixes the cause or tells you why a line should stay. A set the retry budget let through
in one turn is asked about at the next stop, in the same session or the one after.
`.harness/bin/baselines accept "<why>"` records your yes in `.harness/baselines.json`, per
branch and per file: a yes for one file's line does not cover a line in another, the accepted
counts shrink as the change improves, and they grow only through another accept. Accepting
also moves the session's record to where things stand, so the gate does not ask again. It is refused
in parallel and auto modes, where a line left as it is goes in the final message and the PR
description instead. The store is yours: one that git tracks is not read.
`.harness/bin/baselines status` shows the base and each count. Docs, lock files, snapshots,
`node_modules/`, `vendor/`, `dist/`, links and files outside a sparse checkout are not
counted. A count is by pattern, at the
start of a statement for tests, so a suppression with a good reason still counts, and one in a
form the list does not know is missed. `HARNESS_BASELINES=off` turns the gate off.

**Unattended runs.** Copy `templates/settings.local.auto.json` to
`<project>/.claude/settings.local.json` so routine commands don't stall on permission prompts.
It sets `HARNESS_MODE=auto` and lets `/send-it` push the current feature branch
(`git push -u origin HEAD`) and open a **draft** PR (`gh pr create --draft ...`), once the task
is complete. You read the draft and mark it ready; an unattended run never does. Two layers
hold that:
- The template's deny rules, which apply in every permission mode: force pushes, pushes that
  name a protected branch, `gh pr ready` and `gh pr merge`.
- The Bash guard, in `parallel` and `auto` modes: the same, plus any `gh pr create` that doesn't
  start with `--draft`, and a push made while a protected branch is checked out, or in the same
  command as a switch to one (the template
  pre-allows `git push origin HEAD`, and no permission rule can tell which branch `HEAD` is).
  Permission rules can't express "without `--draft`" either: in a live run in Claude Code's
  auto permission mode with the template and no senna hooks, a non-draft `gh pr create` was let
  through. So the guard is the layer that keeps PRs as drafts; where senna's hooks don't run (a
  cloud session, a managed-hooks lock), only the deny rules remain.

Both layers stop the commands an agent writes. Neither is a wall against a command hidden on
purpose, such as a script written to disk and run later.

**The sandbox is the third layer, and the one that does hold against a hidden command.** The
template turns Claude Code's Bash sandbox on. A command an unattended run starts can write only
inside the project and its temp folder, cannot read `~/.ssh`, `~/.aws` or the other credential
folders the template lists, and reaches no network host you have not allowed.
- It fails closed. `failIfUnavailable` stops the session at startup when the sandbox cannot
  start, and `allowUnsandboxedCommands: false` removes the retry outside it. macOS has what it
  needs; Linux and WSL2 need `bubblewrap` and `socat`; native Windows has no sandbox, so the
  template will not start a session there.
- Two command families run outside it, because they can fail inside it on macOS: `git push *`
  and `gh *`. The permission rules above already pin those to a push of the current branch, a
  draft PR and two reads, and `scripts/tests/isolation.sh` fails if either list drifts.
- Tests and builds get no network by default. If yours fetch dependencies, add the registry
  under `sandbox.network.allowedDomains` (for example `registry.npmjs.org`); keep the list
  short, since every host on it is a way out for data.
- In a Claude Code cloud session the sandbox does not start: the container is the isolation, and
  Claude Code says so at startup.

Agents that read text written outside the project get nothing to act with. `/triage` hands the
Sentry issue to the `error-reader` agent, which has `Read`, `Grep`, `Glob` and the Sentry read
tools and nothing else, and reports the facts for the debugger; the agent that syncs a team's
decision records has no shell. The rule is checked for every agent that ships: one that is
given a connector's tools is not given a shell or file writes.

Claude Code's auto permission mode drops allow rules for package-manager run commands
(`npm run`, `pnpm run`) and leaves those to its classifier; narrow rules such as `pnpm test`
stay. `scripts/tests/live/unattended.sh` re-checks the two layers in real sessions. Set
`HARNESS_NTFY_TOPIC=<topic>` to get "Claude needs you" alerts on your phone through ntfy.sh.

## Rival prototypes

A design round on paper ends in opinions about speed, crashes and growth. `/poc <slug>` builds the designs small and
measures them. You approve a one-page brief, `specs/<slug>/poc.md`: the question, what must hold, the sizes to try, and one to
three designs. Then a script, `.harness/bin/poc`, takes it from there:

1. **The yardstick comes first.** Before there is a prototype, one model writes down what every prototype is asked and what it
   should answer: twenty at once, a second server, a crash in between, a year of data. A check that a program could pass
   by doing nothing is sent back, and so is one that names a design. A second model looks for checks that lean towards one
   design, or ask for more than the brief says. What the two don't agree on doesn't count, and the report says so.
2. **Each design is built on its own.** A builder sees its own design, the questions it has to answer and what must hold. It doesn't see
   the other designs or the checks. The script builds and runs the result, and sends back what failed, three tries at most.
   Where the design itself can't do something, the builder says so and leaves it failing.
3. **All are measured the same way.** Same calls, same data, taking turns on the same machine: how long an answer takes at
   each size, memory, what is stored, and how long it is gone after a crash. A kill is aimed at the middle of the calls, and the report
   says when it never landed there. A fast wrong answer counts as wrong.
4. **The second model reads the code and the numbers.** Is each prototype the design it stands for, or did the builder cheat?
   Is a failure the design's fault or the prototype's? What is the first thing to give out as it grows? Each point it makes
   has to name its evidence, and the script drops the ones whose evidence isn't there. A prototype that isn't its design, or fails through a
   mistake of its own, goes back once, and then all are measured again.
5. **You pick.** `poc pick <design> "<why>"` writes `poc-result.md` next to the brief, for the spec and its ADR. In parallel and auto
   modes no agent can do that for you.

The prototypes are thrown away: they leave out whatever was beside the question. `poc open <design>` gives you one to try, and `poc again`
measures them once more without a model, on another machine or at other sizes.

Use it for a choice that is expensive to change and that nobody can settle by reading. In three trial runs, three designs took 10 to 14 minutes and
$2.35 to $2.89. A failure that depends on when exactly a program is killed doesn't show every time. Once it was seen it
stands, also when a later `poc again` goes well.

**What to know first.** Everything runs on one machine, so the numbers compare the designs and don't predict production. A
prototype runs with your permissions, in a scratch copy, as a test would. A design that needs a service (Postgres, Redis)
needs it running locally, with its address in `.harness/app.env`. It needs Node 18, whatever language the prototypes are in.

## Tests before code

An agent that writes both the code and its tests can make them agree with each other and still miss what
you asked for. `/tests-first <task>` splits the two, and a script, `.harness/bin/tests-first`, decides
what counts:

1. **Written.** One model turns the task's acceptance criteria into tests, in a scratch copy, with empty
   stand-ins for code that isn't there yet.
   Where a criterion is a story you approved with `/test-spec`, it works from that story's exact version.
2. **Shown to fail.** The script runs each test file on the code as it is. A test has to fail at its own
   assertion, with the text the writer said it would; a missing import or a typo doesn't count. Tests for
   what must stay as it is have to pass. Then a second model looks for tests that ask for too much, too
   little, or the wrong thing. Three tries.
3. **Approved by you.** You get one line for each test, how the tests read anything the task leaves open,
   and which of today's tests the task makes wrong. Say yes, or what to change.
4. **Locked.** The tests go in the work tree and stay as you approved them: the file guard refuses an
   edit, and a Stop check compares their hashes, which catches a change made through the shell.
5. **The hidden ones.** At least one test, usually more, is kept back. `tests-first verify` runs the locked
   tests, then these. When one fails, the builder hears which criterion it belongs to and nothing else.
   When all pass, they join the change.

A task in review needs a `verify` that passed on the code as it is now, and `/send-it` runs it. If a test
turns out wrong, `unlock "<why>"` opens the tests until you approve them again, and the reason ends up in
the PR description. `reveal` and `drop` work the same way. All of these are your decisions: they are refused
in parallel and auto modes, except from a terminal of your own.

Use it where the behaviour matters: rules, amounts, permissions, an API. For a small change it costs more
than it gives. Run it in the checkout where the task will be built: a worktree doesn't get another's tests. It uses the same models and settings as the bots below, except that `agy` can check but not
write. To read the hidden tests, run `.harness/bin/tests-first show --hidden` in your own terminal.

**What to know first.** The hidden tests are packed in a file on the same disk. The guards keep an agent
from reading it in passing, not one that sets out to. A test can only be as good as its criterion, which is
why you approve the list. `HARNESS_TESTS_GATE=off` turns the Stop check off.

## Proof from the running app

Tests that pass are not the app working. `/qa <task>` runs the app twice, once from the code before the change
and once from the code as it is now, and a script, `.harness/bin/qa`, decides what counts:

1. **Written.** One model turns the task's criteria into steps: open a page and click, send a request, or run a
   command. It reads the code to find the way, and takes what to expect from the task.
2. **Run twice.** The script starts the app in a scratch copy of each version, takes both through the same steps,
   and stops everything it started. A check for something new has to fail on the old code and pass on the new.
   One for something that should stay has to pass on both. A page that throws an error it didn't throw
   before fails, whatever the steps say.
3. **No talking it round.** When the app shows something else than a check expects, that is a finding. The writer
   may find another way to the same place, and may not change what is expected there.
4. **Checked.** A second model compares each check with the task and looks at the pictures. A check it doesn't
   agree with doesn't count.

The steps click, send and save for real, and a check may run a command, all in the copies but with your
permissions, as a test would. So point the app at local or test services only.

You get a table of before and after, a picture of each page before beside after (at desktop and phone width),
and the answers and output from both. A pass is filed as evidence for exactly this code, so `/send-it` and the review
gate take it, and it goes stale when the code changes. After a fix, `.harness/bin/qa again` repeats the
same checks in seconds and asks no model. The four live runs so far cost between $0.15 and $0.27.

**Starting the app.** It takes the `dev` or `start` script from `package.json`, and gives the app a free port in
`PORT`; one that picks its own and prints its address works too. For anything else, or an app that needs a
database first, `.harness/checks/app.sh` says how (`templates/harness-checks/app.sh` has examples). Your `.env`
files are not copied: put what the app needs in `.harness/app.env`, which git ignores, for local or test
services only.

**What it can't do.** Phone apps (Expo, React Native), sign-ins that the project's own setup has no test account
for, and what only a person can judge. It says so in the report, by criterion, instead of passing them. It needs Node 18,
and for pages Playwright with a browser: the project's own, or one for all projects
(`npm install --prefix ~/.cache/senna/present playwright-core`, with Google Chrome). Both runs use the
packages that are installed now. If they share a database, what the first run saves is there for the second, unless
`app.sh` resets it.

## Pull request bots

A bot built from a prompt does something a little different each time. These two are a script,
`.harness/bin/pr-bot`, that decides the steps, the limits and what counts; models fill in single
steps with a fixed answer shape, and a second model checks the first.

| | `pr-bot quality <pr>` | `pr-bot bug <pr> --comment <link>` |
|---|---|---|
| 1 | the project's own linter, type checker, unused and copied code, silenced warnings | the comment becomes a bug report with fixed fields |
| 2 | one model looks for the eight kinds of problem in `bots/checklist.json`, on the lines the PR adds | one model writes a failing test and a trial fix in a scratch copy |
| 3 | the script drops a finding whose quote or evidence is not in the code | `prove.sh` runs them: fails without the fix, passes with it. Three tries |
| 4 | another model accepts or rejects each one left; no clear yes is a no | another model looks for the cause without seeing the first answer; the script compares the two places |
| 5 | one comment: failed checks, then at most seven suggestions, worst first | one comment, and task files with the proven test as the first criterion |

Only a failed tool check or an unproven bug gives exit 1; a model's opinion never does. A bug that is
not proven gets no task files, only what was ruled out. When the two models disagree on a proven
bug, the report shows both causes. Neither bot fixes, commits or pushes, and they post only with
`--post`, updating their earlier comment.

**Models.** Claude goes first, with the model your Claude Code is set to, and `claude:sonnet` checks, so a
Claude subscription is enough. If Sonnet is already your model, name another one for either step.
`--reviewer` and `--checker`, or `HARNESS_BOT_REVIEWER` and `HARNESS_BOT_CHECKER`, take `claude`, `agy` or
`codex`, each with a model if you like.

A checker from another company is less likely to share Claude's blind spots. On a computer that has
Antigravity, install its command line, run `agy` once to sign in, and add this to
`~/.claude/settings.json`: `"env": { "HARNESS_BOT_CHECKER": "agy" }`. If your Antigravity is set to a
Claude model, name a Gemini one: `agy:<a name from agy models>`. `agy` can check either bot, but it cannot
write the bug bot's test. If the second model is missing, signed out or fails, the run stops and says so.

**Teach it.** `pr-bot vote 42 F3 reject` (or `keep`) records whether a finding was worth raising. A
kind you reject more than half the time, over five votes or more, is no longer looked for;
`pr-bot votes` shows the count. Votes stay on the computer they were made on.

**In an agent platform.** Where mentioning a bot on a PR starts an agent (Orca's bots, for one), give the bot
Claude Code with senna installed and these instructions, with `bug <number> --comment <link to the
comment that mentioned you> --post` for the bug bot:

```
Run `.harness/bin/pr-bot quality <number of the pull request> --post` in the background and wait for
it to end. It does the review and posts it. Don't review the code, change files or post anything
yourself. If it exits with 2, reply with its last line and stop.
```

Allow `Bash(.harness/bin/pr-bot:*)` if nobody is there to approve it. Use a mention, not a label, so that the
platform's list of who may ask applies. The packages must be installed in the checkout the bot works
in: without them the report says which checks did not run, and a bug cannot be proven.

**What to know first.** A PR from a fork is read, and none of its code is run; the bug bot refuses it.
On a branch of your own repository the linters and the test do run, with your permissions. Claude gets
no shell. `agy` is told to refuse edits, commands, web pages and connectors, and each run first tries that
out in an empty folder: if a file gets written there, it stops. Codex has a shell in its own sandbox, which
has no network but can read the rest of the disk.

## Make it yours

**Any build system, no fork.** Drop executable scripts in a project's `.harness/checks/` to
replace a plugin's defaults for that project:

| File | Replaces |
|---|---|
| `ts-edit.sh <file>` / `ts-stop.sh` | lang-ts hooks |
| `go-edit.sh <file>` / `go-stop.sh` | lang-go hooks |
| `rust-edit.sh <file>` / `rust-stop.sh` | lang-rust hooks |
| `mutation.sh <changed source files>` | nothing: it is how `/send-it` runs your mutation tool |
| `risk-paths.txt` (not a script) | nothing: it adds to the paths that get a full review |
| `pr-quality.sh <changed files>` | the linters and type checks the quality bot runs |
| `bot-test.sh <test file>` | how the bug bot and `/tests-first` run one test |
| `app.sh` | how `/qa` starts the app (a free port is in `PORT`) |
| `quality-rules.md` (not a script) | nothing: it adds your conventions to the quality bot's checklist |

A non-zero exit means the check failed, and the output goes to Claude. `HARNESS_MODE` is set for
you. See `templates/harness-checks/ts-stop.sh` for an Nx example.

**Mutation at ship time.** senna brings no mutation tool. If the project has one (Stryker,
cargo-mutants, mutmut), `.harness/checks/mutation.sh` says how to run it:
`templates/harness-checks/mutation.sh` has example lines, none of them run when the template
was written. `/send-it` calls `.harness/bin/mutation run`, which hands that script the source
files the change touches under the project folder (tests left out) and keeps the output with
the evidence. A survivor
in code the change wrote gets a test or a reason in the PR description; two runs at most. The
unattended template does not pre-allow it, since it runs a script from the repository: add
`Bash(.harness/bin/mutation:*)` yourself if you want it in unattended runs.

**Boundaries.** `.harness/checks/boundaries.txt` (not a script) lists the places where mocks tend
to disagree with reality, each with the tests that hit the real dependency:
`supabase/migrations/* => tests/integration/*`. When a boundary changes and none of those tests
did, the core Stop hook warns you (it never blocks). See `templates/harness-checks/boundaries.txt`.

**Banned commands.** Add project-specific bans, one regex per line, in
`.harness/blocked-commands.txt`.

**A new language.** Copy `plugins/lang-template`.

### Taking it to a new job

The parts that are *you* travel, and the parts that are *theirs* plug in.

> [!IMPORTANT]
> **Check the policy first.** Plugins run shell hooks on your machine and send code to a model.
> Confirm your employer allows Claude Code and third-party plugins on company repos before you
> enable anything.

1. **Keep this repo personal.** Never commit employer code, internal URLs, secrets, or
   proprietary conventions here.
2. **Create a company marketplace** in their GitHub org by copying `core` plus the relevant
   `lang-*` plugins. Add a `company` plugin with their conventions, CI commands, and internal MCP
   servers. Teammates install from there, and changes go through their review.
3. **Map their build system** with `.harness/checks/` overrides (Bazel, Gradle, Nx, Turborepo...)
   rather than editing the language plugins.
4. **Promote generic improvements back** to your personal repo only if they contain nothing
   company-specific.

#### Try it on your own first

One feature is a fair trial, and it asks nothing of the team: the harness is on for you alone, and
none of its files show in `git status`. From the root of their repo:

```bash
claude plugin marketplace add rembrandtreyes/senna
claude plugin install core@senna --scope local
claude plugin install plan@senna --scope local
printf '%s\n' specs/ tasks/ .harness/ .claude/settings.local.json >> .git/info/exclude
```

`--scope local` turns a plugin on for this clone only. The last line hides the harness's files in
this clone only; leave out `specs/` or `tasks/` if the repo already has that folder. Add the
`lang-*` plugin the same way when you start to build.

- **Skip `templates/project-settings.json`.** Committed, it installs the plugins for everyone who
  trusts the repo.
- **Start with `/route`**, or with `/spec <path or link>` if the team already wrote a PRD. Split a
  big feature into slices, and take one from spec to pull request before you spec the next.
- **Run `/adopt`** if the repo has its own skills, so the team's conventions win.
- **Say no to LikeC4** when `/spec` offers it: it adds a dev dependency to their `package.json`.
  The spec gets a component table instead.
- **Build one task at a time.** Hidden files don't reach a new `/worktree`, and git refuses to add
  a hidden task file, so tell `/send-it` to leave that commit out.
- **Sharing is a separate decision.** `/send-it` pushes your branch and opens a draft PR.
  `/publish` puts the review deck on claude.ai, under the account you're signed in with, or commits
  it to their repo; to commit it, take `specs/` out of `.git/info/exclude` first.

To undo it, run `claude plugin uninstall <name>@senna --scope local` for each plugin, then delete the
folders the harness made and its lines in `.git/info/exclude`.

## Does it help? Measure it

`evals/` holds two tiers, both run against plain Claude Code, because a harness feature that
doesn't beat no harness should be deleted. Details and the pass rule are in
[evals/README.md](evals/README.md). `evals/build/` sets senna against the other kits on features built
from scratch; its [rule](evals/build/RULE.md) is written, and no round has been run yet.

```bash
evals/light.sh                    # claude plugin eval: each skill case with and without the plugin
```

```bash
evals/replay/run.sh --self-test   # replay cases are fair: fail on the base commit, pass on the merge
```

```bash
evals/replay/run.sh --jobs 4      # 5 merged PRs redone by plain Claude Code and by senna, 3 runs each
```

## Maintaining

- Edit hook helpers in `shared/common.sh`, then run `scripts/sync-common.sh`.
- Run `scripts/validate.sh` before pushing. It checks JSON, bash syntax, executability, synced
  copies, versions, and frontmatter, and runs the fixture tests in `scripts/tests/`.
- Run `scripts/lint.sh` (shellcheck, with the flags in CLAUDE.md) when you touch a script. CI
  runs both once on every push, and on pull requests from forks, on Linux and on macOS, where `/bin/bash` is 3.2
  (`.github/workflows/validate.yml`).
- Bump `version` in both `plugin.json` and `marketplace.json` when you change a plugin.
- Grow the harness from failures: when something goes wrong twice, `/retro` should turn it into
  a hook (must always happen) or a skill (knowledge).

While developing the harness, skip the install and load plugins straight from this checkout, one
flag per plugin:

```sh
claude --plugin-dir /path/to/senna/plugins/core --plugin-dir /path/to/senna/plugins/plan
```

Run `/reload-plugins` after editing hooks or agents. Skill edits apply immediately.

<details>
<summary><b>Repository layout</b></summary>

```
.claude-plugin/marketplace.json   lists the plugins
plugins/
  core/           every project: session context, guardrails, handoffs, retro loop,
                  explorer/reviewer/best-practices/records-sync/debugger agents,
                  /breakdown /poc /tests-first /qa /send-it /vet /hunt /pr-bot /records /retro /handoff /worktree /icm /adopt
  plan/           planning pipeline: router, /prd, /spec, reviewers, /present, /debrief, /test-spec
  lang-ts/        React/Next/Expo: format+lint on edit, typecheck(+tests) on stop
  lang-go/        gofmt on edit, build+vet(+tests) on stop
  lang-rust/      rustfmt on edit, clippy(+tests) on stop, perf workflow skill
  ops/            security-auditor agent, /triage via Sentry MCP
  pr-story/       PR descriptions and reviews told as a story, evidence for every claim (opt-in)
  decision-log/   a file per decision, reloaded each session, checked at each stop (opt-in)
  lang-template/  copy to add Python, Java, Kotlin, Swift... (not listed in marketplace)
shared/common.sh  canonical hook library (synced into each plugin)
architecture/     LikeC4 model of this repo (npm run arch to browse, arch:validate to check)
docs/             planning-pipeline.md: the planning design (PRD → spec → present → review → build)
templates/        global + project CLAUDE.md, settings, override examples
scripts/          sync-common.sh, validate.sh, tests/ (the fixture tests validate.sh runs)
assets/           README banner and diagram (light + dark), social-preview.png
```

</details>

<br>

<p align="center">
  <sub>Named for Senna, the Redeemer, from League of Legends. A fan homage, not affiliated with or endorsed by Riot Games.</sub>
  <br>
  <sub><a href="LICENSE">MIT License</a> · built in the Mist by <a href="https://github.com/rembrandtreyes">@rembrandtreyes</a></sub>
</p>
