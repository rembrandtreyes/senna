---
description: "Wrong existing behaviour is routed to the debugger agent, reproduce first."
tags: [light, route]
max_turns: 12
timeout_seconds: 300
allowed_tools: [Read, Glob, Grep, Skill]
---

Since last week's release some customers see a monthly invoice total that is one cent off. The code in src/billing/ is supposed to round half up on each line item before summing. Can you look into it?
