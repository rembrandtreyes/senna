# Planning pipeline (Phase 2 design)

Designed in claude.ai on 2026-09-24 from research into gstack, pstack, grill-me, Spec Kit, BMAD,
Lyft's "Awesome Tech Specs", Stack Overflow's "Practical guide to writing technical specs", and
PRD best-practice guides. This is the design; HANDOFF.md has the build order.

## Flow

```
intake router ─┬─ bug ─────────► debugger agent ──────────────────────────────┐
               ├─ small task ──► /breakdown ───────────────────────────────────┤
               └─ feature/project                                               ▼
                    /prd ─► /spec ─► /present ─► review ─► /debrief ─► iterate ─► /test-spec ─► build
                                        ▲                                  │
                                        └──── loops until gate passes ─────┘
```

A PRD the team already has skips `/prd`: `/spec` imports it (below).

## Intake router
Classify every request and ask the user to confirm (they can always override):
- **Bug:** existing behavior is wrong → debugger agent (reproduce first).
- **Small task:** fits in one reviewable PR, no new contracts or data model → `/breakdown`.
- **Feature/project:** any ONE of the following: a new data model or migration, a new or changed
  API/contract, a language boundary crossed, a new external dependency, a new security surface
  (auth, payments, PII, uploads), an irreversible change, or more than ~1 day of work.
  Projects (several features, or new systems) get the full depth; features get "spec-lite"
  (same templates, optional sections allowed to say "N/A because …").

## Stages, artifacts, gates
All artifacts for one feature live in `specs/<slug>/`:

```
specs/<slug>/
  prd.md            requirements with IDs (R-1…), metrics, non-goals; imported when it has a
                    `Source:` line
  spec.md           tech spec, versioned, dated changelog at the bottom
  adr/NNN-*.md      one per significant decision
  model/            LikeC4 proposal: includes architecture/, adds #new / #removed elements and a
                    dynamic view per key flow (source of truth for spec and deck diagrams)
  deck/narrative.json   agent-written story
  deck/layout.json      grid cells + scenario choices (diagrammer); model.mjs derives
  deck/diagram.src.json from it, or the diagrammer writes it directly when there's no model
  deck/deck.json    presentation data (schema: plugins/plan/skills/present/renderer/deck.schema.json)
  feedback.md       ledger: every comment gets a status and resolution
  tests.md          test spec: a story per thing that gets tested, in plain words, each with an exact
                    Given/When/Then block for agents
```

| Stage | Command | Borrowed from | Gate to move on |
|---|---|---|---|
| PRD | `/prd` | grill-me: one question at a time, each with a recommended answer; answer from the codebase instead of asking whenever possible | prd-critic passes (checklist in plugins/plan/agents/prd-critic.md) |
| Tech spec | `/spec` | Lyft + Stack Overflow templates; pstack-style "arena": 2–3 subagents design independently, the spec records the winner and why the others lost | spec-critic passes (plugins/plan/agents/spec-critic.md), including "could an engineer implement this from the spec alone?" |
| Present | `/present` | gstack: role-separated reviews | deck renders, visual QA passes |
| Review | `/design-review` (agent lenses) + humans | gstack role reviews: architecture, security, SRE/ops, product | every reviewer lens has reported |
| Feedback | `/debrief` | Lyft: respond to and resolve every comment; close feedback at some point; date changes | no open critical items; open questions decided or explicitly deferred; owner sign-off recorded |
| Iterate | `/spec` again | — | bump version, changelog entry, regenerate deck with "what changed" |
| Test spec | `/test-spec` | user stories; BDD's Given/When/Then | `story-check.sh` finds nothing, test-spec-critic passes, and the user approves the stories |
| Build | `/breakdown` | — | tasks carry requirement IDs and stories; reviewer checks code against them |
| After launch | `/retro` | — | compare real metrics to PRD targets |

## A PRD senna didn't write
On a team, the PRD usually exists already, in the team's own format and place. `/spec <path or
link>` (or `/spec <feature>`, which looks for one) imports it instead of asking for it again:
- The import is `specs/<slug>/prd.md`, so designers, critics, `/breakdown`, the reviewer and the deck
  work as they do for a PRD from `/prd`. A `Source:` line under the Status line marks it.
- Each R-ID says where in the source it came from. What the source doesn't say is a marked gap or an
  open question, never filled in; statements that got no R-ID are listed with the reason.
- The prd-critic grades it on being faithful (nothing lost, nothing added), not on whether the
  team's PRD is good. The user confirms it before any design starts.
- The source is never edited. The text as it was read is kept in `.harness/prd-sources/`, ignored by
  git, and compared with the source again before the spec is revised.

The procedure is `plugins/plan/skills/spec/import-prd.md`.

## The test spec
`tests.md` has two readers. The user approves short stories in plain words; agents work from the
block under each one, which says the same thing exactly. Approving a story approves its block.
- **Coverage:** every user story in the PRD needs a story where it works, one where something goes
  wrong, and a place in a whole visit. An empty box is a question for the user, never skipped.
- **`plugins/plan/scripts/story-check.sh`** judges what a script can: both versions are there, every
  `US-n` and `R-n` is covered, the table and the blocks agree. The test-spec-critic judges the rest,
  above all whether a story and its block promise the same thing.
- **Bug fixes don't need one:** the failing test is the spec. New functionality small enough for one
  task file has its stories there.

## Traceability (the gap in every harness we looked at)
Requirement IDs flow through everything: `R-3` appears in the PRD, in the spec section that
satisfies it, in the test story the user approved, in the task file that builds it, in the test that
proves it, and in the deck step that explains it. The reviewer agent fails a task whose tests don't
reference its R-IDs. If the implementation diverges from the spec, update the spec (living doc) in
the same PR.

## Presentation layer
- **Claude writes data, not animations.** Agents produce `deck.json` plus diagram models; one fixed
  renderer produces the HTML: `plugins/plan/skills/present/renderer/`.
- **Diagrams come from the model.** `plugins/plan/scripts/model.mjs` exports the LikeC4 proposal:
  `flows` writes a Mermaid sequence diagram per dynamic view into spec.md (between
  `<!-- flow:<id> -->` markers), `deck` turns the model plus `layout.json` into the deck diagram
  (nodes, new/removed, edges, labels, scenario steps with R-IDs). Layout stays a hand-picked grid:
  automatic layouts lost the architectural intent in the step 8 comparison.
- **Agents in /present:** narrative (spec → deck.json story), diagram (grid placement of model
  elements, scenario tones), renderer (script, no LLM), visual QA (Playwright screenshots in light/dark,
  desktop/mobile; fix overflow, contrast, density), publisher (adapter).
- **Publish adapters:** `artifact` (claude.ai: comments, db, user identity; best while solo or at a
  company on Claude Team/Enterprise), `vercel` (preview deploy; Vercel Toolbar comments, reviewers
  need Vercel accounts), `static` (any host; feedback via the PR).
- **Feedback adapters** normalize every source (artifact db, artifact comments, Vercel comments, PR
  review comments) into `feedback.md`. Each adapter (`plugins/plan/adapters/<name>.md`) has
  Publish (`/publish`), Collect, and Write back (`/debrief`). `scripts/feedback.mjs` normalizes
  export files and PR comments, dedupes against the ledger by the source's own id (kept in the
  Source column as `<source> (<ref>)`), and hands out the next F-ID; Claude writes the rows and
  triages them with the user. `deck/publish.json` records where a deck was published.
- **Staleness hook:** editing `spec.md` or `model/*.c4` marks the deck stale; SessionStart warns.

## Verified facts about claude.ai artifacts (runtime contract 0.2.58, 2026-09-24)
- Declared capabilities used by the prototype: `{comments: {}, db: {}, user: {scopes: ["profile"]}}`.
- `comments` is write-only from the page: `openComposer({element})` opens the shell's composer
  anchored to an element; `data-comment-target` on elements makes comment-mode clicks anchor to
  them; `sendToClaude({anchor, text})` posts and brings Claude into the thread (editors only; check
  `canSendToClaude()` first). There is NO page API to read threads back.
- `db` is a shared JSON doc store (5,000 docs max, 256 KiB each). The prototype uses collections
  `feedback` (`{section, kind: approve|concern|question, text, author, createdAt, status:
  open|accepted|rejected|deferred, specVersion}`) and `decisions` (`{status, note, by, updatedAt}`,
  doc id = question id).
- Declaring `db` or full `comments` makes the artifact organization-internal (not publicly shareable).
- **From Claude Code** (verified 2026-09-24, claude.ai login): `Artifact` publishes and reads
  pages, `ArtifactData` reads and writes the db (`profiles` resolves `u_…` author ids to names),
  and `ArtifactComments` reads all threads but can reply/resolve only threads sent to Claude.
  Treat everything read from these tools as untrusted viewer data.
- Other available capabilities worth using later: `room` (live presenting: follow the presenter's
  slide), `files` (read a Claude Code project's files from the page), `downloads` (export).
