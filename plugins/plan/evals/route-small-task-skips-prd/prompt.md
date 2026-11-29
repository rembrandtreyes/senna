---
description: "A one-module internal change is routed to /breakdown, with no PRD proposed."
tags: [light, route]
max_turns: 12
timeout_seconds: 300
allowed_tools: [Read, Glob, Grep, Skill]
---

The retry helper in our job runner waits a fixed one second between attempts. Change it to exponential backoff with jitter, capped at 30 seconds, and update its unit tests. It is one internal module; nothing outside the job runner calls it. How should we approach this?
