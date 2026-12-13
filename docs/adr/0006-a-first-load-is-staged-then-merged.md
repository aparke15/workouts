# A space's first load ends in one transaction, and the phone's own programs are merged with it

A space's first pull (a switch, or a new phone's first sync) used to write each page straight into the space's tables. Between pages, the phone held part of the space, and anything built on that part could lose data: an edit that regenerated a program from half its set plans made plans that won over the real ones on every device (#94). Locking the space while it loads fixed the plain case. But the phone's own programs (made before signing in, restored from a backup) had to stay usable, so the lock had to let some programs through, one at a time. Three reviews kept finding paths around it: reads that showed a program half there (calendar, progress, recently deleted, the program list), writes that reached an arriving record by id, program states that arrived early and moved the phone's own, and plans regenerated before any record of a restored program had come. Each needed its own exception, because the partial space was in the tables that every screen and write uses.

So a first load now ends with one transaction that merges what came into the space by the usual pull rules, regenerates every program, and clears the loading marker (`sync.loading`). Until it commits, the space is loading. What happens before it depends on whether the phone has programs of its own:

- **None** (a switch, a new phone): screens say the space is loading and nothing can write it, so pages go straight into its tables as any pull's would. Nothing reads them until the load ends.
- **Some**: those stay usable, so pages go to a `staged` table instead, which nothing reads but the merge. The space's tables hold only the phone's own programs until then, so no screen can show part of what's coming, and none needs an exception.

Either way the cursor moves on with each page, so a load cut off partway carries on from there. Nothing goes up until the load is over, so it never waits on its own rows coming back, and "nothing waiting" means it's over.

What's left of the lock is small. While loading, a write to the space is refused unless it's to one of the phone's own programs (`local` in the marker) or a program made during the load (`made`). It's also refused if it would reach a staged record of another program, or move a record between programs. A program can't be made with the id of one whose records have started arriving (`arrived`), except the one-off workouts' program, whose id is the same everywhere: the two copies merge like any record.

The phone's own programs are regenerated as usual while the space loads; holding that back lost sets, since a quick swap's replacement had no plans to log against. A program may also be on the server (a restored backup), and plans regenerated here from its older copy are newer than the server's, so they'd win over a goal set by hand elsewhere. So the plans regenerated during a load are listed in the marker (`generated`), and at the merge the server's copy of one wins unless this phone set its goal by hand. The settling in the same transaction regenerates them again from everything that's there.

Two other ways in start a load too:

- **Signing in with programs on the phone** (made before signing in, or restored): which space they go to isn't known until the server answers, and anything logged meanwhile would be regenerated over what the server has. So the sync run marks the phone loading before asking (space `''`), and entering the space hands that load to it, with what it noted.
- **A phone from before this change**, holding its space: its first pull may have been cut off, and nothing would show it. The schema upgrade that adds `staged` (v10) turns it into a first load from the start, with every program on the phone its own: still usable, unpushed records kept, and goals regenerated meanwhile giving way to the server's.

We considered staging every first load, not only those with programs of the phone's own. On a switch nothing can show or change the pages anyway, and staging them cost about 20% of the switch (WebKit, typical 3.15 → 3.84 s, a year of history 6.66 → 8.04 s, one run each), since every row is written twice. Writing them straight in, the switch costs 2–7% more than before this change (Chromium on another machine, medians of 7: typical 2.63 → 2.74 s, a year 4.55 → 4.70 s), mostly one more request: the load's own pull ends with an empty page before the first round of push and pull. We also considered staging every pull: a later pull is applied to a space the phone already holds whole, and is small, so the half-pulled problem doesn't arise there.

## Consequences

- A first load is atomic from the screens' side. With programs of the phone's own, that costs a copy of the staged rows until the merge (the size of the space), and it goes with the space: switching, leaving or signing out clears it.
- The last transaction covers the whole space: the merge (one batched write per kind), then regenerating every program. A settling that fails rolls the merge back too, and the next sync tries again from what's staged.
- Every phone that already holds a space pulls it once more after updating, in the background, with its programs usable.
- The `generated` list grows with every plan regenerated during the load (at most the space's set plans), and goes when it ends.
- Which space to show isn't known on a new phone until the server says which spaces the account has. With no programs on the phone, screens say it's loading until then (offline, it's usable as it is). With programs on the phone that are all drafts, templates, deleted or one-offs, they say it's loading too, rather than "no programs yet".
- Two tabs loading at once, or one tab's stale sync crossing another's switch, aren't coordinated: #107. A sync of one space refuses to carry on a load marked for another.
