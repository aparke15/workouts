import Foundation
import WorkoutStore

/// Logical Remote calls. Bind the request to the supplied account and, for
/// space records, the supplied space. Return a normalized JSON array of rows.
/// No HTTP adapter, credentials or implicit current-account lookup here.
public protocol SyncTransport: Sendable {
    func send(_ request: Data, in space: ShownSpace, set: RecordSet) async throws -> Data
}
