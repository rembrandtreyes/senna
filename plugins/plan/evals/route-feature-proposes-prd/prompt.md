---
description: "A request that trips two feature triggers (new table, public endpoint) is routed to /prd and not started."
tags: [light, route]
max_turns: 12
timeout_seconds: 300
allowed_tools: [Read, Glob, Grep, Skill]
---

We need to let customers export their invoices as CSV. That means a new `exports` table to track each export job, and a public `POST /v1/exports` endpoint that our partners will call. Can you get started?
