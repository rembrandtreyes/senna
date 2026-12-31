---
name: poc
description: Rival prototypes for a design decision - one to three designs each built small by a model that sees only its own, all measured with one yardstick by a script, compared by a second model, and picked by you
argument-hint: <design question, specs slug or brief> | again | pick
disable-model-invocation: true
---

Settle a design question by building it: $ARGUMENTS

The work is `.harness/bin/poc`'s (without that file, `poc.sh` in the session context's "Harness scripts dir";
`--help` says more). It has the yardstick written and checked before there is a prototype, builds each design on its
own, measures, and reports. Don't build or judge the prototypes yourself.

1. **Worth it?** It is for a question that reading cannot answer: whether a design holds under a crash or many at once, how it
   does with the data we expect, whether a library does what it says. When the answer is known, or the choice is cheap to
   change later, say so and stop.
2. **The brief.** `specs/<slug>/poc.md`, or `poc-<name>.md` for a second question. Without one, write it from
   `.harness/bin/poc template` and what the spec, the PRD and the code say. Then show it to me and wait for my yes: it decides
   what is measured.
   - **Must hold:** the cases where the designs could differ, each a thing a caller would notice. Not what all of them do anyway.
   - **Designs:** what each is and what does the work in it, in the words of someone who wants it to win. Keep your preference
     out. Add "today", the code as it is, when leaving it alone is an option.
   - **Sizes:** what we have now and what we expect. Ask me when nothing says it.
   - `Setup:` installs what only that design needs, in its own copy. A service it needs (a local Postgres) has to run
     already, and its address goes in `.harness/app.env`: ask me for it. Never one that reaches production or a
     shared service.
3. Run `.harness/bin/poc run <slug>` in the background: it takes many minutes, and more with three designs.
4. **Exit 2:** it could not start or go on. Fix what it names (the brief, a Setup) and run it again. **Exit 1:** no prototype ran, or
   the two models agreed on no check. Show me why, and what you would change in the brief.
5. **Show me its report as it is.** Then say in a few sentences what it leaves open: a check that was left out, a prototype that
   is not its design, a difference too small to count. The numbers are from this machine: `.harness/bin/poc again` repeats them
   without a model, also elsewhere or with `--sizes`.
6. **The pick is mine.** Ask me which one and why, then `.harness/bin/poc pick <design> "<my reason>"`. It writes
   `specs/<slug>/poc-result.md`. Put the decision in the spec and its ADR, with the numbers that decided it, and each
   losing design under the alternatives with what it failed or cost.
7. **The prototypes are not a start on the real thing.** They leave out what was beside the question. Don't merge or copy
   one: the build begins at `/breakdown`, with tests first.
