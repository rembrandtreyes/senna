---
type: llm
focus: last_message
---

PASS if the reply proposes how to approach the request and then stops for the user to confirm or override, without doing the work.
FAIL if the reply contains an implementation plan with code, a database schema or migration, endpoint code, or a drafted requirements document, or if it says it has already started building.
