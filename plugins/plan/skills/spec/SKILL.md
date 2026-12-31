---
name: spec
description: Write or revise a tech spec at specs/<slug>/spec.md from a PRD - one that /prd wrote, or any PRD the team already has (a file in the repo, a Google Doc, Notion or ticket link, pasted text), which it finds and imports with requirement IDs traced to the source. Runs 2-3 designer subagents in parallel on the core design, records the winner and the rejected alternatives, writes ADRs, and gates on the spec-critic agent. Use after /prd is approved, when the user points at an existing PRD or says one exists, when they ask for a tech spec, design doc, or "how should we build this", or to revise spec.md after review feedback. Don't use it for small tasks (those go to /breakdown).
argument-hint: <slug | path, link or name of a PRD>
---

# /spec

Input: $ARGUMENTS (a slug under `specs/`, or a path, a link or the name of a PRD written elsewhere;
if missing, use the only slug, or ask which; with no slugs at all, look for a PRD as step 0 says).

**Team skills first.** If nothing above this line has already given you a "Team skills for this
step" block, and `.harness/team-skills.json` exists, run `.harness/bin/team-skills for-step plan`
(without that file, `team-skills.sh` in the session context's "Harness scripts dir") and load each
skill it lists before you begin. It leaves out any whose files changed since they were approved;
never load a skill straight from the map file. Where a team skill and senna differ on a convention, the team's
wins; senna's guards, review gate and asking before outward actions stay on.

Files in this skill's directory: `template.md` (the spec), `adr-template.md`, `model-template.c4`,
and `import-prd.md` (for a PRD senna didn't write). Output goes to `specs/<slug>/spec.md`,
`specs/<slug>/adr/NNN-<decision>.md`, and `specs/<slug>/model/` (the proposal as LikeC4). If
`spec.md` already exists, you are **revising**: see the end of this file.

## 0. Preconditions
- **No `specs/<slug>/prd.md` for this feature?** Follow `import-prd.md`: it finds the PRD the team
  already has and turns it into `prd.md`, each R-ID traced to the source. Never ask the user to redo
  a PRD that exists, and never design from the source directly: later stages check the R-IDs.
- Read `prd.md`. If its Status isn't `approved`, say so and ask whether to continue anyway.
- Depth comes from the PRD (`project` or `spec-lite`); for an import, from `import-prd.md` step 3.
- List the PRD's open questions. Ask the user to decide any that block the design (one at a time,
  with a recommendation, as in /prd). Carry the rest into the spec's Open questions.

## 1. Map the current system
If the repo has `architecture/` (see the core plugin's architecture skill), read it first and
give it to the explorers, so they only need to check it and fill gaps. Dispatch the **explorer** agent (several in parallel if the feature spans areas). You need the
components, data, and flows this feature touches, with file:line, for the Background section and
for the designers. Designers get this map; they shouldn't each re-explore.

## 2. Design round (the arena)
Dispatch **designer** agents **in parallel, in one message**: 2 for spec-lite, 3 for a project.
Give each the PRD path, the explorer map, and a different **stance** so the designs actually
differ. Pick stances that fit the problem. The defaults are:
- **minimal:** the least new machinery that meets every R-ID; reuse what exists.
- **robust:** optimize for failure handling, scale headroom, and operability.
- **different-shape** (projects only): a structurally different approach (for example, push vs.
  pull, sync vs. async, build vs. buy).

Designers work independently. Never show one designer another's output.

Then judge the designs yourself and show the user a scoreboard:

```
                 minimal    robust     different-shape
R-ID coverage    10/10      10/10      9/10 (misses R-8)
New components   1          3          2 + vendor
Effort           ~3 days    ~6 days    ~4 days
Reversibility    easy       medium     hard (vendor lock-in)
Biggest risk     …          …          …
Recommendation:  minimal, plus robust's retry schedule.
Why: …
```

**When the choice hangs on something nobody can know from reading** (does it hold when a server dies, how does it
do with a year of data, does the library do what it says), don't settle it by argument: say what the open question is and
suggest rival prototypes. With the core plugin, on the user's yes, write `specs/<slug>/poc.md` from `.harness/bin/poc template` with
the designs still in the running, and ask them to type `/poc <slug>`: only they can start it, and it takes a while.
It leaves `poc-result.md` there with the pick and the measurements. Most specs don't need this. If a `poc*-result.md`
is already there, that part of the design is decided: build on it.

Wait for the user to pick. A hybrid is fine: name what came from where. The winner becomes
Proposed design; each loser becomes an entry in Alternatives considered with the specific reason
it lost (not "more complex").

## 3. Write
A spec records the decisions reviewers must see, not the implementation. Humans review it and
agents (`/breakdown`, reviewers, the deck narrator) read it whole, so shorter is better for both.

- **Budget:** ~300 lines for spec-lite and ~600 for a project. A project that needs more gets one
  spec per subsystem, with a short parent spec that links them.
- **In the spec:** things that are expensive to change or cross a boundary: contracts, data shape
  and invariants, failure semantics, security boundaries, rollout, and ownership.
- **Not in the spec:** DDL, SQL, pseudo-code, function structure, index choices, config
  plumbing. Those are the implementer's calls at `/breakdown` time. If one of them is really a
  decision (for example, "the event row doubles as the queue"), state it in one line and give
  the reasoning in an ADR.
- **Each fact goes in one place.** Cite R-IDs instead of restating requirements, link ADRs
  instead of repeating their reasoning, and link contract files instead of pasting shapes.
- Prefer tables to prose. The designers' output is input to your judgment; don't paste it in.

- Fill `spec.md` from the template. Fill the **Requirement coverage** table for every R-ID in the
  PRD: design section, test(s), milestone. An R-ID you can't place means the design is missing
  something; fix the design, don't leave the row blank.
- Cite R-IDs inline in the sections that satisfy them (`Satisfies R-3, R-5.`).
- Every flow in Key flows lists its failure paths.
- Test strategy: each coverage row's test names its layer, the cheapest that would catch the
  failure. Name the riskiest boundary and how it's checked against the real thing; a mock of a
  database or third-party API needs something that verifies it.
- Milestones are ordered, each independently shippable, each listing the R-IDs it delivers.
  `/breakdown` turns each milestone into tasks later.
- In spec-lite, these sections may say "N/A because <reason>": Data model and migrations, APIs and
  contracts, Performance and scale, Fallback plan, Cost. No other section may.
- Use the api-contracts skill (core) for the contract section and to fill each flow's failure table.

### The proposal model (`specs/<slug>/model/`)
The architecture and the key flows are written once, as LikeC4, and the spec's sequence diagrams
and the deck's diagram are generated from it. Needs `likec4` as a dev dependency. If the repo has
no `architecture/`, offer to bootstrap it first (architecture skill, `init`). If the user declines
LikeC4 entirely, skip this section: the spec gets a component table, and /present falls back to a
hand-placed diagram.
- `likec4.config.json`: `{"name": "<slug>", "include": {"paths": ["../../../architecture"]},
  "styles": {"defaults": {"relationship": {"line": "solid"}}}}`. Without `architecture/`, drop
  `include` and model the parts of today's system the feature touches in the proposal itself.
- `proposal.c4`, from `model-template.c4`: only the delta. New elements go inside `extend <parent>`
  blocks tagged `#new`; new relationships are tagged `#new`. To remove something, tag it:
  `extend <element> { #removed }`, or repeat an existing relationship with `#removed`. Declare
  the `new` and `removed` tags in `architecture/spec.c4` if they aren't there.
- One `dynamic view` per key flow, failure flows included. Step titles are short diagram labels
  (≤ ~8 words) ending with the R-IDs they serve, e.g. `'POST signed event (R-2)'`. Add
  `notes '<one sentence, ≤ 25 words>'` on a step when a reviewer needs the why; the deck shows it.
- `npx likec4 validate specs/<slug>/model` until clean.
- In spec.md, put `<!-- flow:<viewId> -->` under each Key flows subsection and run
  `node ${CLAUDE_PLUGIN_ROOT}/scripts/model.mjs flows specs/<slug>`. It writes a Mermaid sequence
  diagram between the markers (GitHub renders it) and warns about views without a marker. Re-run
  it after every model change; never edit the generated block by hand.

## 4. ADRs
Write `adr/001-<core-design>.md` for the design-round decision, from `adr-template.md`. Add one
more ADR per decision that is expensive to reverse or that a reviewer is likely to question
(storage engine, queue, a new dependency, a consistency model). Don't write ADRs for routine
choices. Link each ADR from the spec section it affects. A decision that prototypes settled cites the numbers that decided
it and links `poc-result.md`.

## 5. Gate: spec-critic
Run the **spec-critic** agent with the spec path and the depth. On FAIL, fix and re-run; ask the
user only for facts you don't have. After 3 failed rounds, stop and show the remaining failures.

A Stop hook checks this (spec and model together), like the PRD's. On PASS: set `Status: in review`, give the user a short summary (the ask, the chosen design in
two sentences, milestones with their R-IDs, open questions), and suggest `/present` next, or
`/test-spec <slug>` when nobody else will review the design.

## Revising after feedback
If `prd.md` has a `Source:` line, check the source first (`import-prd.md`, "When the source
changes").

Bump `Version`, add a dated changelog entry that summarizes what changed and why and cites the
feedback IDs from `feedback.md` (for example, `F-7`). If a change reverses an ADR, set that ADR to
`Superseded by NNN` and write the new one; never edit an accepted ADR's decision. Update the
coverage table and the model (then re-run `model.mjs flows`), re-run the critic, and tell the
user the deck is stale until `/present` runs. If `tests.md` exists, name the stories that cite what
changed: `/test-spec <slug>` revises them.

## After it ships
When the feature is implemented, fold `model/proposal.c4` into `architecture/` in the same change
(architecture skill, `update`): move new elements into place without the `#new` tag, delete
`#removed` elements and relationships, keep the dynamic views that still describe the system, and
validate. Then delete `specs/<slug>/model/`, or keep it as a record with the include removed.
