# Preserve web records and expose typed Swift models by feature

Decision for #115. Applies to WorkoutDomain, WorkoutStore and the iPhone UI.

## Decision

Keep validated JSON as the canonical payload for shared records. Use
[RecordValue and RecordKey](../../ios/WorkoutKit/Sources/WorkoutDomain/RecordValue.swift)
to preserve fields, numbers and UTF-16 identity across SQLite, backup and
replication. Keep pending and refusal metadata separate as described in
[ADR 0008](0008-native-local-store.md).

Use typed Swift models for commands, session state and derived views, as in
[WorkoutSession](../../ios/WorkoutKit/Sources/WorkoutStore/WorkoutCommands.swift)
and [ProgramSchedule](../../ios/WorkoutKit/Sources/WorkoutDomain/ProgramSchedule.swift).
When extracting screens, centralize repeated field access and validation in
feature projections. A display fallback must never be written back as a user edit.
Apply changes to the latest validated record in the scoped transaction and
preserve fields the feature does not own.

## Why

Decoding every payload into a fixed Codable struct and encoding it again can
drop fields introduced by another client. Optional decoding can collapse an
absent key and explicit null. Swift String equality can also combine distinct
web keys. For example, editing an exercise name must retain an unfamiliar
progression field and leave the original ID unchanged. Typed projections give
the compiler a way to check screen inputs without making a partial view of
the record authoritative.

## Costs and checks

JSON field names and missing values require runtime checks. Keep raw access
near the adapter, reject invalid writes, and test unknown fields, missing
versus null, distinct keys, tombstones and backup round trips. See
[ReviewRegressionTests](../../ios/WorkoutKit/Tests/WorkoutDomainTests/ReviewRegressionTests.swift)
and [ADR 0009](0009-web-native-compatibility.md). Revisit the storage choice
if a versioned codec can demonstrate equivalent round trips across supported
clients or profiling identifies a material cost. This decision needs no
schema change or data migration.
