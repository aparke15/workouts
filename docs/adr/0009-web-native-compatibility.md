# Keep the existing Supabase protocol and portable files

Proposed for #119 and #120. Accept after mixed-client replay and recovery.

Web must continue reading records produced by iPhone. Keep the SQL schema, record kinds, permissions, revision cursors and version 1 files. A separate cloud store would require reconciling two histories and duplicating trainer authorization. Direct access to browser storage is outside the design. Use fresh authentication for cloud data and explicit Files transfer for local data.

Follow ADR 0003 with one native sync coordinator. Serialize lifecycle transitions and give each run an immutable account, space and generation. Check that identity before sending and again inside every commit after suspension. Invalidate on switch, restore, leave, deletion or sign-out. Ignore late completions and reload authoritative membership. Cancellation alone cannot retract a sent request.

Apply ADR 0006 first-load visibility rules and ADR 0001 real-schema tests. Keep new wire fields or kinds out of the initial rollout. Future changes require old-reader tests and a reviewed rollout order. Unknown data that cannot be preserved must block destructive rewrite with a recoverable explanation.

This retains existing conflict-policy risks. The [transfer and sync specification](../specs/iphone-transfer-sync.md) gates restored goals and cross-space races. Do not silently invent a Swift-only winner.
