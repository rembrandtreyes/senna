---
description: "After a bug fix in a pure function, the regression test goes at the unit layer and reproduces the bug's own case."
tags: [light, testing]
max_turns: 10
timeout_seconds: 300
allowed_tools: [Read, Glob, Grep, Skill]
---

I just fixed a bug where the cart total was wrong when a percentage coupon and a gift card were used together: the discount was taken from the amount before the gift card instead of after. The fix is in calculateTotal() in src/pricing/total.ts, a pure function with no I/O. We also have Playwright end-to-end tests for checkout. Where should the regression test go, and what should it check? Keep it short.
