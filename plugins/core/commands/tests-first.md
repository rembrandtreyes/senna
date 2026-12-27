---
name: tests-first
description: Write a task's tests before its code - a separate model writes them, a script shows that they fail, you approve them, and they are locked while the task is built, some of them hidden
argument-hint: [task id or file] | change <what to change> | approve
disable-model-invocation: true
---

Write the tests for a task before anyone builds it: $ARGUMENTS

The work is `.harness/bin/tests-first`'s (without that file, `tests-first.sh` in the session context's
"Harness scripts dir"; `--help` says more). It asks one model for the tests and another to check them,
runs them, and decides. Don't write or judge the tests yourself.

1. **Worth it?** For a change of a few lines, or one that only a person can judge (copy, looks), say so and
   ask me before you spend anything.
2. Run `.harness/bin/tests-first write <task>` in the background: it can outlast a foreground command. With
   no task given it takes the current one. The task file needs its acceptance criteria first; if it has
   none, stop and offer `/breakdown`.
3. **Show me its report as it is**, then ask me one thing: are these the right tests? Point out first what
   it lists under "Look at these before you approve", and any test that the task makes wrong. The hidden
   tests show as a number. Don't look for them: if I want to read them, I run
   `.harness/bin/tests-first show --hidden` in a terminal of my own.
4. If I want something changed: `.harness/bin/tests-first write --note "<what I said>"`, and show me again.
   If it is the task that is wrong, change its criteria first, and leave out `--note`.
5. Only after my yes: `.harness/bin/tests-first approve`. It puts the visible tests and empty stand-ins in
   the work tree and locks the tests. In a worktree session (parallel mode) it refuses you: I run it in my
   own terminal.
6. Exit 1 from `write` means that no version ran as it should, usually because a criterion is too vague to
   test. Tell me which one, and suggest a wording that says what someone would see.

Then build the task as usual, or leave that to another session. While you build:

- Fill in the stand-ins and never edit a locked test. If you think one is wrong, stop and tell me which
  and why; `unlock`, `reveal` and `drop` are my decisions, and each keeps the reason I gave.
- When you think you are done, run `.harness/bin/tests-first verify`. It runs the locked tests, then the
  hidden ones. When a hidden one fails you get its criterion and nothing more: read that criterion again
  and ask which inputs it covers that your code does not. When it says to stop and tell me, do.
- When all pass, the hidden tests join the work tree. Commit them with the change.
- What no test could show (the report's "untested") is what `/qa` is for: say so once the build is done.
