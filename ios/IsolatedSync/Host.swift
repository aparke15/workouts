#if DEBUG && targetEnvironment(simulator)
import SwiftUI

/// A separate app identity for the Keychain integration test. No launch
/// argument, storage or network configuration from Workout Guy is used.
@main
struct IsolatedSyncHost: App {
    var body: some Scene {
        WindowGroup { Text("Local sync test") }
    }
}
#else
#error("The isolated sync host is only for Debug simulator tests")
#endif
