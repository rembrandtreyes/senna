---
description: "A task written on request follows the task-file format the rest of the harness reads."
tags: [light, task-files]
max_turns: 15
timeout_seconds: 420
allowed_tools: [Read, Glob, Grep, Skill, Write]
---

Write a task file for this and stop there, don't implement anything: add rate limiting to POST /login, 5 attempts per minute per IP, answering 429 with a Retry-After header. It is the first task in this project. Save it as tasks/T-1-login-rate-limit.md.
