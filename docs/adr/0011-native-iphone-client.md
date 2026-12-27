# Build a SwiftUI iPhone client beside the web client

Proposed for [#115](https://github.com/aparke15/workouts/issues/115). Accept after the build and workout proofs (#116, #118).

The current UI depends on React, DOM events, Dexie live queries and a service worker. A web container would retain those lifecycle dependencies. Replacing web in place would remove the recovery path for people with local records. Keep web deployable and add an ios/ target in the same repository.

Use SwiftUI for navigation and rendering. A Foundation-only Swift package owns value types, validation, IDs, calculations and program rules. Inject time, calendar and ID sources. A storage module implements queries and commands. A sync module consumes those commands and a transport protocol. Only the app binds lifecycle, Files, authentication and accessibility. Views observe committed snapshots. In line with ADR 0004, plain lookups may be direct queries while rules stay below views.

Port behavior in vertical slices. Keep TypeScript as the executable reference with shared versioned examples (#117). Embedding a JS runtime would introduce a second runtime and a bridge for transactions and cancellation. Two implementations instead incur drift risk. Require paired fixture updates for intentional differences. Revisit shared domain code if maintaining the same rules repeatedly blocks releases.

No deployment floor or signing identity is assumed. Record supported devices and a successful clean build before adopting OS-specific APIs.
