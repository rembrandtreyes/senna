---
name: test-spec
description: Write or revise the test spec at specs/<slug>/tests.md - what gets tested, as short, plainly written stories that the user approves, each with an exact Given/When/Then block that agents write the test and build the feature from. Covers every user story in the PRD, then gates on the test-spec-critic agent. Use after /spec and before /breakdown, when the user asks what will be tested, for test stories, acceptance tests or a test plan for a feature, or when an approved story has to change. Also for new functionality too small for a spec (the stories go in its task file). Don't use it for a bug fix (its failing test is the spec) or to write test code.
argument-hint: <slug | task file>
---

# /test-spec

Input: $ARGUMENTS (a slug under `specs/`; if missing, use the only slug, or ask which. A file in
`tasks/`: see "A task with no spec").

**Team skills first.** If nothing above this line has already given you a "Team skills for this
step" block, and `.harness/team-skills.json` exists, run `.harness/bin/team-skills for-step plan`
(without that file, `team-skills.sh` in the session context's "Harness scripts dir") and load each
skill it lists before you begin. It leaves out any whose files changed since they were approved;
never load a skill straight from the map file. Where a team skill and senna differ on a convention, the team's
wins; senna's guards, review gate and asking before outward actions stay on.

Two readers share this file. The user reads the stories and decides whether the right things get
tested. Agents work from the block under each story, often with nobody to ask, so a block has to be
enough on its own. Fill `template.md` in this skill's directory and write it to
`specs/<slug>/tests.md`, as `Status: draft` with the `Approved by` placeholder left in. If that file
exists and was approved, or the user has been shown it, you are **revising**: see "Changing a story".
A draft you just edit.

## 0. Preconditions
- Read `prd.md` and `spec.md`. No `spec.md`, or its Status is `draft` (its critic hasn't passed):
  say so and propose `/spec <slug>`. `in review` is fine: the user can then approve the design and
  the stories together.
- A PRD with no User stories table (an older one, or "N/A"): work out the rows from its
  requirements, number them `US-1`…, and put them in the Coverage table. Tell the user they are
  yours. Don't edit the PRD for it.

## 1. Find what the agents will need
Dispatch the **explorer** agent for: the tests closest to this feature, how they get a real
database, a signed-in user and sample data, how one test is run, and the existing route, screen or
command each story should follow. That fills the `Follow` lines. Don't plan the implementation, and
don't take expected results from the code: they come from the PRD and the spec, or a mistake in the
code becomes the test.

## 2. Write the stories
**Which ones.** Each user story in the PRD needs a story where it works, a story where something
goes wrong, and a place in at least one whole visit (one person comes in, does several things, leaves). Take the
trouble from the PRD's Unhappy paths, the spec's failure tables and its trust boundaries.

**Story or unit test?** Everything in Unhappy paths gets a story. For any other case, ask what
happens if it breaks. It's a story if someone would:
- see, or learn about, what isn't theirs;
- lose or change something they didn't mean to;
- be told a thing was done when it wasn't.

It can be one more try in a story that already does nearly the same (in its words, its `When` and its
`Then`). The rest, such as a needless error on a harmless repeat, goes under "Left to unit tests": the
user sees what was left out, and the builder covers it.

Data that belongs to someone gets a story for each thing that can be done to it, tried by someone
with no access. Where people can have some access but not all, someone like that tries each one too;
one story can hold those tries.

About ten stories is a feature. More than that means it's two: propose the split.

**The story** is for someone who doesn't read code. Write it like a page of product documentation:
- The title says what happens: "Sam can't open Alex's report".
- Two to five short sentences in the present tense: what a named person does, then what the app shows
  them. Bring in a second person only when the story needs one (Alex shares, Sam opens). A whole visit
  can run longer.
- Use the app's own words: the label on the button, the name of the page, the message as it appears.
  With no screen, use the verbs a person would (shares, opens) and quote the message from the spec;
  where the app shows nothing, leave that out.
- No status codes, field names or internal names, here or anywhere else the user reads: the Coverage
  table, "Left to unit tests" and the open questions.
- Say the thing itself. No analogies, jokes or storytelling, and no words that can't be checked
  ("correctly", "gracefully", "seamlessly").
  - Not: Sam peeks at Alex's report, but the app keeps the secret safe.
  - But: Sam opens the address of Alex's report. The app shows "Report not found".
- **Expected result:** what is true afterwards, as something the person could check. The test has to
  check all of it.
- **Checked by:** the kind of test, in plain words.

**The block** is for agents, and says the same thing exactly:
- `Covers`: the `US-n` and `R-n` it proves. Every R-ID is in some block, or in "Requirements with
  no story" with why and what tests it (a latency target, a log line). An unhappy path with no R-ID
  cites the requirement it protects.
- `Given`, `When`, `Then`: real values from the spec's contracts: the path, the status, the field,
  the text of the message, what is stored afterwards, and what must not happen. `When` is one
  action and the reads that show its effect, or one person's several tries that all end the same way.
  A whole visit numbers its steps, and its `Then` lines use the numbers. A value or an action neither
  document gives is an open question (step 3), never a guess; names, sample text and ids in `Given`
  are yours to make up.
- `Check`: the layer first (`unit`, `component`, `integration`, `contract` or `e2e`), then what runs
  against what. The cheapest one that would catch the failure (testing skill), with the real
  database; for an outside service, say what stands in for it and what keeps that honest. A whole
  visit is `e2e` when there is a screen, and `integration` through every step when there isn't.
- `Follow`: the nearest code and the nearest test of the same kind, one line each, as `path:line`
  and its name (`src/notes.js:9 the GET route`), since the build will move the lines. For a
  new route that is the route beside it. `none: <why>` when there is nothing like it.
- A label can repeat (two `Then` lines). Indent a line that continues the one above.

**Numbers stay.** The test keeps its story's number and title as its name, so a number is never
reused or renumbered.

## 3. Close the gaps
What only the user can settle is written down, so it is there for whoever reads the file next:
- A box in the Coverage table you can't fill says `Missing: <question>`.
- Anything else is a line under `## Open questions` with your recommended answer: a value or an
  action the documents don't give, or a mistake you found in the PRD or the spec (don't edit them
  here). Write the story the way you recommend, even where an approved document says otherwise: the
  question is what tells the user.

Run `${CLAUDE_PLUGIN_ROOT}/scripts/story-check.sh specs/<slug>`. Fix every `problem` line; the
questions are its `open` lines. Ask the user about those one at a time (as in /prd). An answer
becomes a story, a changed story, or `accepted: <why> (<name>, <date>)` in the box, and its question
goes. **Nobody there to answer:** leave them open and go on. They don't stop the critic or
`in review`, but the script fails an approved test spec that still has one.

Then run the **test-spec-critic** agent with the path to `tests.md` and to that script. On FAIL, fix
and re-run. After 3 failed rounds, stop and show what's left. If you can't run agents here, leave
`Status: draft`, say the critic hasn't run, and stop: don't grade it yourself. A Stop hook checks for
its PASS, like the PRD's.

## 4. Approval
A PASS covers that exact text: change only the Status line after it, or run the critic again. Set
`Status: in review` and show the user, in one message: every story as written, without the blocks;
the Coverage table; what was accepted as a gap or left to unit tests; the open questions, each with
your recommendation, first if there are any. Say that approving a story approves its block too.
Ask them to approve. The critic passing is not approval; only the user approves.

On a yes, with no question left open, set `Status: approved` and `Approved by: <name>, <date>`, and
suggest `/breakdown <slug>`. If `spec.md` is still `in review`, ask for the design in the same message
and record that yes in its Status line too; a yes to the stories alone isn't one.
In `auto` mode with nobody there to answer, leave it `in review` and end with the same message. The
build waits.

## Changing a story
Changing a word of a story the user has seen or of its block, removing one or adding one means:
bump `Version`, back to `Status: in review`, a dated changelog line naming the stories and why, the
script, the critic, and the user's yes again (show only what changed). A removed story stays as
`### ~~Story 4: <title>~~ removed: <why>`, so its number stays taken.
- **An agent says a story is wrong:** take its reason and evidence to the user. Never bend a story
  to match the code.
- **A story and its block disagree:** ask the user which one is right. Don't pick.
- **The PRD or the spec has a newer version than the header names:** re-check the stories that cite
  the changed IDs or contracts, then update the header.

## A task with no spec
For new functionality small enough for one task file: add `## Test stories` to that file, with
stories in the same form (at most three; `Covers` only if the task has R-IDs). Run
`story-check.sh <task file>`, skip the critic, show the user the stories, and on a yes add
`Stories approved by: <name>, <date>` under the heading.
