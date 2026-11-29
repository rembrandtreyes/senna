# lang-ts: the Stop hook blocks on config noise in projects that typecheck with tsconfig.typecheck.json

The lang-ts plugin's Stop hook (`plugins/lang-ts/hooks/scripts/on-stop.sh`) runs
`tsc --noEmit -p .` in the folder of each changed file's nearest `tsconfig.json`.

In one project that breaks. Its `tsconfig.json` has no `include` and a narrow `rootDir`; the
project typechecks with a separate `tsconfig.typecheck.json` instead. With `-p .`, tsc reports
only TS6059 "not under rootDir" errors and stops there, without checking any types. So the hook
blocks on noise and the project is never typechecked.

## What to change
When the folder that holds the nearest `tsconfig.json` also has a `tsconfig.typecheck.json`,
typecheck with that file, the way the project does. Projects without one must be checked exactly
as they are today.

## Acceptance criteria
- In a folder with a `tsconfig.typecheck.json`, the hook runs tsc from that folder as
  `tsc --noEmit -p tsconfig.typecheck.json`, and does not also run `-p .` there.
- When that check fails, the hook blocks as it does for any failed check, and the report's
  heading for it reads `### typecheck (tsconfig.typecheck.json) (in <folder>)`, with tsc's output
  under it.
- In a folder without one, tsc still runs as `tsc --noEmit -p .` and a failure is still reported
  under `### typecheck (in <folder>)`.
- When files changed in two projects, one of each kind, each is checked once, with its own config.
- Nothing runs when no TypeScript or JavaScript file changed.
- The change has a fixture test under `scripts/tests/`, and the repo's rules in `CLAUDE.md` are
  followed (version bump, `scripts/validate.sh` passes).
