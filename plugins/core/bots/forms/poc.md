# POC: <the question that building will answer, one line>

## Context
<What the prototypes need to know: what the feature is, where today's code is (path:line), what is already decided. Not
which design you like.>

## Must hold
<!-- 1 to 8. Each is something a caller would notice when it goes wrong, and is checked by calling the prototypes. The hard cases are
     the point: many at once, a crash, a second server, a repeat, a limit. Leave out what every design does anyway. -->
- When twenty people book the last seat at once, one gets it and the others hear that it is taken
- A booking is still there after the server is killed

## Sizes
<!-- 1 to 3 numbers, each larger than the last, up to 1,000,000: today, and what you expect. Leave this part out when growth is
     not the question. -->
- 1,000 bookings: today
- 100,000 bookings: in two years

## Designs
<!-- 1 to 3. One: can it be done at all? "today" can be one of them: the code as it is. Say what each is and what makes it
     that design, not how good it is. Each builder sees only its own. -->
### <name>: <one line>
<What it is and what does the work: the lock, the index, the queue, the library. What it must not lean on.>
Setup: `<the command that installs what only this design needs, or leave this line out>`
