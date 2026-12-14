import Foundation

public protocol SyncTransport: Sendable {
    func send(_ request: Data) async throws -> Data
}
