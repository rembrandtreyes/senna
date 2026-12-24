# Test spec: <feature name>

Status: draft | in review | approved   ·   Version: v1   ·   Approved by: <name, date>
PRD: specs/<slug>/prd.md <v1>   ·   Spec: specs/<slug>/spec.md <v1>

What gets tested, told as short stories. The block under each story says the same thing exactly,
for the agents that write the test and build the feature.

## Coverage
| User story | It works | Something goes wrong | Whole visit |
|---|---|---|---|
| US-1 <I can …> | Story 1 | Story 2 | Story 3 |

### Requirements with no story
| Req | Why nobody would see it in a story | Tested by |
|---|---|---|

### Left to unit tests
- <a case that does nobody harm if it breaks, such as a needless error on a harmless repeat>

## Open questions
- <question> (Story <n>). Recommended: <answer, and why>.

## Stories

### Story 1: <what happens, such as "Alex downloads a report">
<What a named person does, then what the app shows them. Two to five short sentences.>

- **Expected result:** <what is true afterwards, as something the person could check>
- **Checked by:** <in plain words: a test that clicks through the app in a browser, a test that asks
  the app directly>

```test
Covers  US-1, R-1
Given   <the people and data that exist before it starts>
When    <the one thing that happens: a request, a command, a click>
Then    <the exact result: status, fields, rows, message>
Check   integration: <what runs against what, such as the API route on a real test database>
Follow  <path:line and name of the nearest code of the same kind>
Follow  <path:line and name of the nearest test>
```

## Changelog
- <date> v1 created
