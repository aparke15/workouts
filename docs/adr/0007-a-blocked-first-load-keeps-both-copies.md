# A first load that can't be settled keeps both copies

A program restored from a backup before signing in can conflict with trained weeks on the server in a way that picking goals can't settle: the records no longer match, or the per-side settings differ. The merge (ADR 0006) rolled back and the review offered only cancel, so the space stayed loading for good and signing out lost what hadn't synced (#180). Now the review offers "keep both copies": in the transaction that ends the load, this phone's version of each program under review becomes a new program (a device copy) and the server's version takes the original's place. The merge rule is unchanged for every other program.

- **The copy is a program import** (`domain/programImport.ts`), not a program copy, which would leave out history and start at week 1. Unlike an import, records keep their own `updatedAt`, which says which of two results for a set is newer. A version ended here stays ended, through `Program.endedAt`.
- **It's all or nothing.** The copy, the server's rows, the restore markers and the loading marker commit together. A review is checked against everything the copy would hold and everything staged; if either has changed, nothing is written and a fresh review shows.
- **The server's current programs stay.** Its program states replace the phone's. One made current or queued only on the phone stays so only where the server has no current program of that type.
- **Training in both counts once.** A copied record's id is `devcopy-<token>-<original id>`. For totals across programs, one live record per original counts: a done set over a skipped one, then the original, then the nearest copy. If the original is deleted, the copy counts. A set logged apart on both sides was planned once, so the copy's log is tied to the server's and the server's result counts. Each program still shows all of its own. New training in either has its own id and counts.
- **It asks once more.** The button sits in a sheet that scrolls, and a press by mistake would put a second program on every phone.
- **Only for someone who can add programs.** A client in a trainer's space is told how to export the program instead.
- **Its program record goes up last,** so an upload cut off partway never gives another phone a program with some of its set plans, which it would regenerate over the real ones (#94).

We considered a new field naming the original instead of the id. It would have put a new field in every backup and in the server's records, and an app that didn't know it could drop it on an edit. Matching training by date and values would have changed what importing a file twice does, and could merge real repeats.

Restoring a file shows the same review, but not this action: cancelling there leaves the phone as it was, so nothing is stuck.

## Consequences

- An app that doesn't know device copies shows the copy as an ordinary program and counts its training twice until it's updated.
- Exporting a device copy and importing the file gives fresh ids, so that program's training counts on its own, as any import's does.
- Where both sides have a different result for the same set, progress shows the server's. The phone's is in the copy.
