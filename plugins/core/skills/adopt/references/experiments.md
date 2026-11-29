# What was tested before /adopt was built

Three short experiments, 2026-11-29, Claude Code 2.1.332, headless (`claude -p`), in a scratch
project with one test plugin. 21 sessions. Each skill's body was one line holding a token, so a
reply showed exactly which skill text had reached the agent. Scripts and transcripts were not
kept in this repo. These are small samples on one version: re-run them when Claude Code changes
how skills load.

## 1. How do names in a subagent's `skills:` list resolve?
A project skill `conv-a`, a plugin (`teamplug`) with its own `conv-a` and a `conv-b`. One run per
agent; the resolution is not random, so one run shows it.

| Agent | `skills:` | `conv-a` came from | `conv-b` came from |
|---|---|---|---|
| project agent | `conv-a`, `conv-b` | the project | the plugin |
| project agent | `teamplug:conv-a`, `teamplug:conv-b` | the plugin | the plugin |
| the plugin's own agent | `conv-a`, `conv-b` | **the project** | the plugin |

- A bare name picks the project's skill, and falls back to a plugin's when the project has none.
- A plugin's own agent does not get its plugin's skill when the project has one of the same
  name: the project's shadows it. So a team skill named like one of senna's changes what senna's
  agents preload.
- `plugin:skill` is exact. The map stores that form for plugin skills.

## 2. Can a hook filter on one skill's name?
Hooks on `PreToolUse` and `PostToolUse` (matcher `Skill`, with and without an `if`),
`UserPromptExpansion` and `SubagentStart`, each logging its input.

| How the skill loaded | Hooks that fired | Where the name is |
|---|---|---|
| Claude called the Skill tool | `PreToolUse` and `PostToolUse` with matcher `Skill` | `tool_input.skill`, as invoked (`conv-a`, `teamplug:conv-b`) |
| The user typed `/conv-a` | `UserPromptExpansion` only | `command_name`; a matcher of `conv-a` on that event fired |
| A subagent preloaded it | `SubagentStart` only, and nothing for the skill | nowhere: the input has `agent_type` and `agent_id`, not the skills |

- `"if": "Skill(conv-a)"` and `"if": "Skill(teamplug:conv-b)"` never fired for those loads. A hook
  cannot filter on a skill's name with `if`; it has to match `Skill` and read the name itself.
- A typed command never reaches `PreToolUse`, so a ledger needs `UserPromptExpansion` too.
- A subagent's preloaded skills are invisible to hooks. The ledger cannot see them, so senna
  injects adopted skills into its own subagents instead of preloading them.

## 3. Is context injected at SubagentStart followed as well as a preloaded skill?
One arbitrary, checkable convention ("every Python function's docstring starts with ZEBRA"),
three agents, five different one-function tasks each.

| Agent | How it got the convention | Followed it |
|---|---|---|
| preloaded | `skills: [conv-zebra]` in its frontmatter | 5 of 5 |
| injected | `additionalContext` from a `SubagentStart` hook | 5 of 5 |
| control | not at all | 0 of 5 |

- On a one-step task, injected context was followed as reliably as a preloaded skill. Five runs
  an arm cannot show a small difference, and a long task with many turns was not tested.

## What /adopt does with this
- The map stores the exact name to invoke, and `/adopt` reports a team skill that shares a name
  with one of senna's.
- One hook script matches `Skill`, reads `tool_input.skill`, and also runs on
  `UserPromptExpansion` and `SubagentStart`.
- senna's subagents get adopted skills through `SubagentStart`, as text telling them what to
  load, so the load is then visible to the ledger as a `Skill` or `Read` call.
