# PRD: <feature name>

Status: draft | in review | approved   ·   Version: v1   ·   Owner: <name>   ·   Updated: <date>
Tech spec: specs/<slug>/spec.md (once written)

## Problem
What's broken or missing, for whom, and the evidence (incidents, tickets, data, quotes).
Write this before anything else. It must NOT describe the solution.

## Users and situations
Who hits this problem, in what situation, and what they do today instead.

## Success metrics
| Metric | Baseline | Target | By when | Who checks it |
|---|---|---|---|---|
| | | | | |

Every metric traces to the problem above. No target, timeframe, or owner = not a metric.

## User stories
What a person can do once this ships, in their own words. One row each.

| ID | Story | Requirements |
|---|---|---|
| US-1 | I can <do something>, so that <why it matters to me> | R-1, R-2 |

A requirement nobody would notice (a latency target, an audit rule) needs no row.

## Requirements
Each is testable by someone who didn't write it. Use measurable language ("p95 < 500 ms", not "fast").

- **R-1** <requirement>
  - Acceptance: Given <context>, when <action>, then <observable result>.
- **R-2** …

### Non-functional requirements
Performance, reliability, security, privacy, accessibility, compliance, with numbers.

## Non-goals
What a reasonable person might assume is included but isn't. Keep this near the top of the
reader's mind; buried non-goals invite scope creep.

## Unhappy paths
Errors, empty states, limits, abuse, partial failure, and what the user experiences in each.

## Dependencies and assumptions
Teams, systems, and facts this relies on. Mark each assumption as verified or unverified.

## Risks

## Open questions
| ID | Question | Owner | Needed by |
|---|---|---|---|
| Q-1 | | | |

## Changelog
- <date> v1 created

