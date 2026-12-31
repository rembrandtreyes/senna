# Recheck of a fix

A hunt proved one or more bugs, and someone has now fixed them. You check the fixes. Each one turned
its own test green, and that is all anybody knows about it: no finder has read the new code. You did
not write it, so don't take the fixer's word for what it handles.

Never edit the repository. Run things in a scratch copy: `bash <prove.sh> open --name <name> --head
<after>` prints its path (installed dependencies are linked in; write only there and in
`<scratch>.tmp`), and `bash <prove.sh> close <scratch>` removes it when you finish. Install, commit and
post nothing. Plan for about 25 tool calls.

## 1. What each fix now promises
Read the scope file (what the change should do, how its tests run), `git diff <before> <after>` and
the findings it fixes. For each, write one line: what must now be
true for every input and every caller, not only the one in the test.

## 2. Old code that got a new job
Most bugs in a fix are not in its new lines. They are in code that was already there and that the fix
now calls, moves, shares or feeds with other data. Code like that was only ever right for its old
callers. For each such function, query, component or setting, read its whole body as if it were new:
- **What can reach it now?** Go to where the data comes from: the code, library or form that writes it,
  with the options it is used with here, the schema or column type, and every other writer. List the
  kinds of value that gives: each type, state, format or shape it can have, several of them together or
  one inside another, then empty, missing, very long, other scripts, and characters the format treats
  as special.
- **Run every kind through the real function**, in one throwaway script, and have the real producer
  make the input when it is installed. Print what goes in next to what comes out, and read each pair as
  the person who gets the result: is anything lost, changed, merged, out of order or unreadable?
- **Its old callers.** When the fix changed shared code, run their inputs through it before and after.

## 3. The rest of the fix
- **The same bug next door:** other callers, types, platforms or entry points with the same defect that
  the fix does not reach.
- **Hidden, not fixed:** an error caught and dropped, a default in place of a missing value, a check so
  narrow that only the test's input passes it.
- **Something it broke:** a guard, an await, an order or an error message the old code had.
- **Something new:** run `bash <the folder of prove.sh>/fix-scope.sh <before>` from the project's folder. A page, route, email,
  table, setting or dependency that the request doesn't name, or an approved story's test that now says
  something else, is a wrong result, however well it works. Its Fix is `take it out`, with the smaller cure
  if you see one; don't look for bugs inside it.
- **More than it was asked:** older code rewritten or repaired that no finding is about. Name it: what
  else uses that code, and does it still get what it got?

## Output
One block per wrong result. Two that need different changes to the code are two blocks, even in one
function; a loss that a comment or the fixer calls known still gets its block.
```
- <path:line>: <what the user gets, and what they should get>
  Quote: `<that line, copied exactly>`
  Input: <the smallest input that shows it, and what produces it in the app>
  Run: <the command> → <what it printed>
  Fix: <the change to make>
```
**One part, several bugs.** When two or more blocks with real harm (data lost or wrong, a hole, a crash, a
failure shown as success) are in the same function, component or piece of state, add a line
`Rethink: <path, the part>: <the states or copies it juggles, and what it could do without>`. Another patch
there would bring the next bug.

Leave out taste, missing tests and bugs that the code had before the fix and still has in the same
way. End with `Held up:` and the kinds of value and callers you ran that came out right, then
`Not tried:` and why. If nothing is wrong, say so in one line above those two.
