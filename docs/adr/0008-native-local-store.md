# Commit local workout changes and replication state together

Proposed for #118. Accept after crash, upgrade and rollback tests.

Use SQLite with a single writer and versioned migrations. Key records by owner namespace, record set, space where applicable, kind and ID. Give anonymous data its own namespace. Store validated JSON with indexed projections for program, day and history queries. Preserve missing fields, integer timestamps and deletion markers. Keep dirty and refused metadata outside exported payloads. Compare decoded values to avoid treating JSON key order as an edit.

Persist session, undo data, loading marker, staged rows and cursors in the same database. A command checks the shown space inside its transaction, writes records, explicitly regenerates affected programs per ADR 0002 and commits replication marks before notifying views. Never await the network in a transaction. Fail closed on migration errors and retain the original store for recovery.

Prefer explicit SQL here because page plus cursor commits and inspection after interrupted writes are critical. SwiftData remains an option if a prototype demonstrates equivalent isolation, recoverability and query performance. Choose the SQLite binding in #118 after testing migration and cancellation. This choice costs schema maintenance and observation code.

Keep one shown space per ADR 0005. Namespace keys defend against stale work and do not authorize retention of departed spaces. Measure switch latency before proposing additional caching.
