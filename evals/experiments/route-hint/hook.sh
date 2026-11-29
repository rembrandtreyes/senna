#!/usr/bin/env bash
# NOT REGISTERED in any plugin. This is the "hint" arm of an experiment (README.md beside it):
# measured on 2026-11-29, the route skill's description alone loaded the skill in 29 of 29
# sessions, so this hook added nothing and was not shipped. It is kept, with its fixture test, so
# the measurement can be repeated when the model or Claude Code changes. Do not add it to a
# hooks.json without re-running run.sh and seeing the description arm fall short.
#
# UserPromptSubmit: when a prompt reads like new work to build, put one line in context that names
# the route skill. Never blocks, and prints nothing for any prompt it is unsure of.
# Quiet for: a typed command, a prompt that already names its route, a question, a bug report, a
# small additive edit (a test, a comment, a log line), work already in progress
# (.harness/current-task), and the unattended modes, where nobody is there to confirm a route.
# Feature-shaped only, on purpose: the router asks the user to confirm, and that round trip is
# friction on a small change. HARNESS_ROUTE_HINT=off disables it.
# It runs from a plugin's hooks/scripts folder (run.sh and the fixture test copy it there), where
# common.sh is.
source "$(dirname "$0")/common.sh"

[ "${HARNESS_ROUTE_HINT:-on}" = off ] && exit 0
is_strict && exit 0
prompt="$(jget '.prompt')"
[ -n "$prompt" ] || exit 0
case "$prompt" in /*|'!'*|'#'*) exit 0 ;; esac
root="$(project_dir)"
[ -f "$root/.harness/current-task" ] && exit 0

# The start of the prompt, lower case, on one line. A long paste after the ask is not the ask.
p=" $(printf '%s' "$prompt" | head -c 1500 | tr '[:upper:]' '[:lower:]' | tr '\n\r\t' '   ') "
has() { printf '%s' "$p" | grep -Eq -- "$1"; }
[ "$(printf '%s' "$p" | wc -w | tr -d ' ')" -ge 4 ] || exit 0

# The user already chose.
has '(/prd|/spec|/breakdown|/route|/debrief|/present|/design-review|just (fix|do) it|skip the router|no (prd|spec)|without a (prd|spec))' && exit 0

# Something to build: a build verb where an instruction would put it, or the shape of a feature.
LEAD='(^ *|[.!?:;,)] +|please |can you |could you |can we |could we |should we |we should |you should |let.s |lets |go ahead and |(need|needs|want|wants|like|have|going|plan|time|able) to |and (then )?|then )'
VERB='(add|build|implement|create|introduce|integrate|migrate|expose|redesign|set up|wire up|stand up)'
SHAPE='(let|allow|enable) (our |the |your |all )?(users?|customers?|partners?|people|admins?|teams?|clients?|them) |an? new ([^ ]+ )?(endpoint|table|service|page|feature|api|integration|flow|screen|command|model|job|queue|webhook|dashboard|column|role|microservice|pipeline)|support for '
has "${LEAD}${VERB}[ ,]" || has "$SHAPE" || exit 0

# A small additive edit is not a feature.
has "${VERB} (a |an |some |more |the |another )?(unit |regression |failing |missing |quick )?(tests?|comments?|log(ging| lines?| statements?)?|todos?|docstrings?|type hints?|types|assert(ion)?s?|blank line|newline|semicolon)( |[.,!?])" && exit 0

line="[senna] This prompt reads like new work to build. Before planning, exploring in depth or writing code, load the plan plugin's route skill and follow it: classify the request, propose the route, and wait for the user. In plan mode too. Skip it only if the user has already named a route."
jq -cn --arg c "$line" '{hookSpecificOutput: {hookEventName: "UserPromptSubmit", additionalContext: $c}}' 2>/dev/null
exit 0
