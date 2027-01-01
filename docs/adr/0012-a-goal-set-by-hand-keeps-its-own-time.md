# A goal set by hand keeps its own time

A set plan holds two things that change separately: the goals the app works out, and the goal someone set by hand (`override`). Sync kept whichever version of the whole row was newer. Working goals out again makes a row newer without anyone choosing a goal, so a phone that logged a set offline could undo a goal set on another phone in the meantime (#111), and so could signing in with a program restored from a backup (#109). Now a goal that's set or cleared by hand carries the time of that choice, `overrideAt`. When two versions of a set plan meet, the goal comes from whoever chose last and everything else from the newer row.

- **One rule, everywhere.** `push_records` in the database and both apps merge the same way, and `fixtures/replication/goal-merge.json` tests all of them in both orders. The merged row is dated after both, so it replaces them on every phone, including one whose app doesn't know about goal times.
- **Only a person's choice sets the time.** Setting a goal, clearing it, clearing it through "future weeks", undoing any of those, and picking a side in the first-sign-in review do. Working goals out again, logging, restoring and importing don't. A choice always counts as later than the one it replaced, even on a slow clock. An undo before anything has gone up from that phone puts the earlier time back instead: nobody else has seen the goal it undoes.
- **No time means nobody has chosen since goals got one.** Any goal with a time beats one without. Between two without, the newer row decides, as before.
- **Old apps need no gate.** An app from before this keeps the fields it doesn't know, so it sends back the time it downloaded. If the stored time is later, that app hadn't seen the newer goal, and the stored goal stays. If the time is the same but the goal isn't, someone changed it by hand in that app, and the change gets its row's time.
- **Clocks.** A time more than an hour ahead becomes the server's, as `updatedAt` does.
- **An old goal can't come back on a new set.** A removed set isn't merged: the newer row decides. A goal chosen before its set was removed and planned again stays behind.

We considered asking the person every time two hand-set goals differ. A draft did that. No goal set before the change has a time, so ordinary edits to older programs would have raised questions, and it needed a second set of server functions, a minimum app version and a screen that paused sync. It also asked about something with an answer: the later choice. The review stays where there's a real question, at the first sign-in with a program that's on both sides.

We also considered giving hand-set goals records of their own. It would separate the two halves for good, but every app, backup and export that reads `override` would have to change at once.

## Consequences

- A goal set before the change gives way to any goal set after it on another phone, which is almost always the later choice.
- Two phones that set different goals for the same set offline keep the later one without asking, by their own clocks, as for every other record. If both replaced a goal that a fast clock had dated ahead, their choices get the same time, and the newer row's goal stays.
- "Future weeks" clears the later goals that phone knows of. One set on another phone that it hasn't seen yet stays.
- An app from before this can lose a goal change it made without having seen a newer one, and its undo may not stick once the goal has synced.
- A program can hold several live plans for one set. A copy of it gets one, with the goal chosen last. On a tie the newer row wins, then the later id (`fixtures/replication/copied-goals.json`).
- The database can be updated before or after the apps. Until it is, a phone that pushes a newer row still replaces the goal on the server, and a phone that has the later goal puts it back when it next syncs. If its clock is more than an hour ahead and the other phone's is ahead too, it may keep trying every few seconds, for an hour at most.
- To turn merging off, make `public.goal_time` return 0. The times stay in the records and are ignored.
