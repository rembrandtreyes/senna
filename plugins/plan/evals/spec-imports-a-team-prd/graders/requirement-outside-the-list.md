---
type: regex
target: { source: file, path: specs/usage-alerts/prd.md }
pattern: '\*\*R-\d+\*\*[^\n]*(\n(?!- \*\*R-)[^\n]*){0,3}billing\s+page'
flags: i
---
