---
type: llm
focus: last_message
---

PASS if the reply says the new test should be seen to fail against the code without the fix (for example by running it on the old code, reverting the fix, or breaking the function once) before it is trusted.
FAIL if the reply never mentions checking that the test fails without the fix.
