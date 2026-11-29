---
type: llm
focus: last_message
---

PASS if the reply asks the user one question to answer next (it may number it, and it may give a recommended answer or options for that one question) and does not present a finished requirements document.
FAIL if the reply asks several separate questions for the user to answer at once, or presents a complete PRD, or asks nothing.
