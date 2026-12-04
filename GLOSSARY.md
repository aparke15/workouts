# workout guy

A local-first workout tracker: programs and logs live on each phone and are kept the same across phones and between trainer and client.

## Language

### Spaces and records

**Space**:
A shared set of programs and logs that its members see. A phone shows one space at a time.
_Avoid_: workspace, room

**Space records**:
The records that belong to a space: programs, days, exercises, planned sets, logged sets, workouts and program states.
_Avoid_: records (on its own), space data

**Account records**:
The records that belong to a person and follow them across every space: body weight entries, account settings and saved timers.
_Avoid_: personal records (that means PRs), personal data

**Record set**:
One of the two groups of records that sync on their own: space records or account records.

### Sync

**Replicator**:
The module that keeps one record set the same on a phone and the server, last write wins per record.
_Avoid_: sync engine, syncer
