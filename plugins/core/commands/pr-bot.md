---
name: pr-bot
description: Run a pull request bot whose steps a script decides, with a second model checking the first - code quality review, or bug investigation with a proven cause and task files
argument-hint: quality <pr> [--post] | bug <pr> --comment <link> [--post] | vote <pr> <id> keep|reject | votes
disable-model-invocation: true
---

Run the pull request bot: `.harness/bin/pr-bot $ARGUMENTS` (without that file, `pr-bot.sh` in the
session context's "Harness scripts dir"). With no arguments, run it with `--help` and ask me which one.

1. Run `quality` and `bug` in the background: a run asks two models in turn and can outlast a
   foreground command. Wait for it to end.
2. The script does the whole job. Don't review the code, look for the bug, or change a file yourself,
   before or after.
3. Show me the report as it is. Don't add findings, soften them, or rank them again. Exit 1 means a
   tool check failed or the bug was not proven: that is a result, not an error.
4. On exit 2 nothing was reported. Give me its last line and what would fix it. Don't switch to
   another model to get past it: the second opinion is the point, so which model gives it is my call.
5. It posts to the pull request only with `--post`, and only I add that. The task files of a proven
   bug stay in the run's folder unless I add `--write-tasks`.
