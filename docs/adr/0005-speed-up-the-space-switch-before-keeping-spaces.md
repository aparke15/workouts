# Speed up loading a space before keeping several on the phone

Switching the shown space is slow, and the obvious fix is to keep several spaces on the phone, since every switch downloads the whole space again. We measured it, and downloading isn't the main cost: about 65% of the wait is writing the pulled records to IndexedDB one at a time, and about 25% is the network. So the phone keeps only the shown space for now, and we make loading one cheaper: write each page in one batch, skip the old space's sync when nothing is waiting to go up, and overlap the requests. That takes a typical switch from 5.9 s to 1.9 s. Keeping several spaces is the only thing that makes going back instant, but it has to get lost access, unsynced changes, sign-out, backups and iOS storage right for records of several clients, so we decide on it after living with the faster switch.

While measuring, we found that a half-loaded space can be edited, and that this loses data: changing an exercise's sets before all its set plans have arrived makes the missing ones anew, and those win over the real ones on every device. That gets fixed first, by not showing a space's records or letting them be edited until its first pull has finished. Faster loading only makes the gap shorter.

## Results

Measured in December 2026 with `perf/` (see its [README](../../perf/README.md)): a trainer with 15 clients, WebKit, a simulated 4G connection, medians in seconds from the tap to the right numbers on screen. Each row adds to the one above, except the last.

| | typical client (2,700–5,200 records) | a year of history (11,500 records) |
|---|---|---|
| before | 5.9 | 13.1 |
| pages written in batches | 3.1 | 7.0 |
| and fewer, overlapping requests | 1.9 | 4.5 |
| and the whole space in one response | 1.8 | 3.9 |
| and unused indexes dropped | 1.7 | 3.4 |
| one database per space, going back to one | 0.13 | 0.14 |
| one database per space, first visit | 1.7–1.8 | 3.5 |

| before | total | writing | network | reading and computing | drawing |
|---|---|---|---|---|---|
| typical client | 5.9 | 3.8 | 1.5 | 0.5 | 0.02 |
| a year of history | 13.1 | 8.8 | 3.3 | 1.2 | 0.03 |

The clients overview is nearly all network. Asking only for the list of clients first, and reading all of them at once instead of four at a time, takes it from 1.2 to 0.6 s with 15 clients, and from 2.9 to 1.3 s with 50 (9.3 to 5.8 s on a weak connection).

Opening the app takes about 0.2 s, the calendar and workout tabs under 0.1 s, the progress tab 0.2 to 0.4 s, and logging a set 0.1 to 0.3 s.

These are for comparing with each other, not iPhone timings: it was WebKit on a laptop, with PGlite standing in for Supabase's Postgres. The fixes were rough prototypes (`perf/prototypes/`).

## Considered options

- **Several spaces on the phone**: deferred. If we do it, one database per space fits best: screens keep reading `db` (ADR 0004) and the sync run stays where it is (ADR 0003). It would need a cap on how many are kept (a typical space takes 8–10 MB), a space with unsynced changes never removed, and a space's database deleted on sign-out and as soon as the phone learns it has lost access. It would also change what "shown space" means in the glossary. Revisit if a switch of about 2 s is still annoying on a real phone.
- **A server function that returns a whole space**: deferred. It needs a schema deployment and saves only 0.1 s on a typical switch. One that returns the overview's summaries may be worth more for a trainer with many clients on a weak connection, where the download itself becomes the limit. We didn't measure that.
- **Dropping unused indexes**: worth 0.1 to 0.5 s. It can go along with the next Dexie version made for another reason.
- **Splitting the main bundle**: rejected. It's cached, so its size only matters on a first visit or an update.
