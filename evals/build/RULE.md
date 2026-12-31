# Head-to-head: the rule

Status: final. The owner approved the stories on 2026-12-26, and on 2026-12-27 a round without a spending
cap, to learn where every contestant stands. This commit comes before the first paid build. From here on
nothing in it changes until the round is reported.

**Question.** Given the same approved stories, does senna leave a better feature behind than the
other kits, and than Claude Code with no kit?

## The round
- **Contestants:** senna, gstack, pstack, Matt Pocock's skills, plain Claude Code (`arms/`).
- **Work:** five features of a real app that needed bug fixes after they first shipped. Each is
  built from the commit before it existed. Cases and hidden checks stay outside this repo.
- **Same for everyone:** the request, the approved stories, the model (Claude Opus 5.6) and the effort
  (high). One build per contestant per feature: 25 builds.
- **No spending cap,** on a build or a review. A build has three hours and a review session one, so that
  one that hangs ends. What each costs is written down as the round goes.
- **Each kit at its best:** its latest version on the day (`kits.sh`, recorded in `versions.tsv`),
  installed and used the way its own docs say. `arms/<kit>.txt` is the whole of it, and cites where
  the flow comes from.
- **Nobody answers questions.** A kit that has a setting for that gets it.

## What is measured
1. **Hidden checks passed.** Two kinds: the approved stories, tested by us, and the bugs that turned
   up after the feature first shipped. No contestant sees either.
2. **Proven bugs left behind.** The same review runs on every finished build (`review.sh`): Claude
   Code's own `/code-review`, with no kit loaded and not told who built it. A bug counts only with a
   test that fails on the build and passes with a small fix. Bugs that one fix cures count once. A
   failed hidden check isn't counted here again.
3. **Weak tests.** Up to 20 deliberate faults are put into the code the build added, one at a time
   (`mutate.mjs`). The count is the ones its own tests don't notice: every vitest setup it has, a
   separate one for database tests included, and not its browser tests.
4. **Code quality.** Duplicated blocks (jscpd), unused files and exports (knip) and functions over a
   complexity of 20 (eslint), in the lines the build added, tests left out. Each limit is the tool's
   own default (`quality.mjs`).
5. **Cost and time**, shown beside the score. They don't decide it.
6. **The reviewer's luck.** In two reviews of the trial's feature one bug was counted once and thrown out once.
   So each proven bug's test also runs on the other builds of the same feature, where it can load. What that finds
   is shown beside the score. If counting it would change the result, the round is reported as not settled.

## Who wins
senna wins the round if, over the five features together, it
- leaves **fewer proven bugs than every other contestant**, and
- passes **at least as many hidden checks as every other contestant**, and
- has **no quality count (4) worse than any other contestant's**.

A tie on proven bugs is not a win. Anything else is a loss, and the release waits. `score.sh`
applies this and nothing else.

## What counts as a build
- One that hits the time limit counts as it stands. That is a result.
- One that died (an API error, a container that went away) is built again.
- One that looked at the source repo, the cases, the hidden checks or another build is marked
  contaminated and built again.

## What this can't show
- Five features can show a large difference, not a small one, and one build each can be lucky.
- senna's bug search was tuned on reviews of the later fixes to three of the five features. senna
  holds no mention of those bugs, but that overlap is reported with the result.
- senna's recheck of its own fixes was added after a trial build of one of the five features, the
  downloads. That result is shown apart as well as in the total.
- Once a kit is tuned on what this round shows, these five features can't prove it got better. That takes new ones.
- The features come from one app, in one language.
- The reviewer is a model. That is why a bug needs a failing test and a fix that cures it.
