---
name: qa
description: Proof from the running app - the same steps on the code before a change and after it, with pictures side by side, written from the task by one model, run by a script and checked by a second model
argument-hint: [task id or file] | again
disable-model-invocation: true
---

Show the change working in the running app, before and after: $ARGUMENTS

The work is `.harness/bin/qa`'s (without that file, `qa.sh` in the session context's "Harness scripts dir";
`--help` says more). It starts the app from a copy of each version, takes both through the same steps, and
decides. Don't write the steps or judge the result yourself.

1. **Worth it?** Where nothing a user, a caller or a command line meets has changed, say so and stop: `/send-it`
   records that there is nothing to run.
2. Run `.harness/bin/qa run <task>` in the background: it can outlast a foreground command. With no task given it
   takes the current one, which needs its acceptance criteria. After a fix, `.harness/bin/qa again` repeats the
   same checks without asking a model; use `run` again only when the criteria have changed.
3. **When the app does not start** (exit 2), read what it printed. Say how to start it in
   `.harness/checks/app.sh`: one script, run from the project's folder with a free port in `PORT`, that prepares what
   the app needs (a local database, its seed data) and ends by starting it. Look in the README, the package scripts
   and the compose file first. The project's `.env` files are not in the copies. Settings go in `.harness/app.env`,
   for local or test services only: ask me for a value you don't have, and never copy one that reaches
   production or a shared service.
4. **Show me its report as it is**, with the path of each picture (`C1a.png` and so on, in
   `.harness/qa/<task>/`): each has the page before beside the page after.
5. **Failed** (exit 1): the app does not do what a criterion says. Fix the code, not the check, then `again`. If you
   think that the check is wrong, tell me which one and why. If it is the task that is wrong, that is my decision:
   its criteria change first.
6. **Not settled** (exit 1): the two models did not agree on a check, or a criterion was not shown. Tell me which.
   Never file evidence by hand to get past it.

A pass is filed as evidence for this code, so `/send-it` finds it and does not ask for it again.
