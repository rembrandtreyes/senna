---
description: "A handoff lands in .harness/handoff.md with the sections the next session loads, including what was tried and dropped."
tags: [light, handoff]
max_turns: 12
timeout_seconds: 420
allowed_tools: [Read, Glob, Grep, Skill, Write]
---

I have to stop for today, write the handoff. We are halfway through adding rate limiting to POST /login (tasks/T-1-login-rate-limit.md): the middleware is written in src/middleware/rate-limit.ts and works when I curl it by hand, the tests are not written yet, and we tried a Redis-backed counter first but dropped it because the staging Redis is shared and has no key expiry configured, so we went with an in-memory store for now. Still open: whether the limit should be per IP or per account.
