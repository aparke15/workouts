import XCTest
@testable import WorkoutDomain
@testable import WorkoutStore

final class PhoneBackupTests: XCTestCase {
    private func temporaryURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return dir.appending(path: "phone.sqlite")
    }

    private func seed(_ store: WorkoutStore, _ initial: JSON) async throws {
        try await store.command(in: .local) { tx in
            for kind in RecordKind.allCases {
                let rows = initial[kind.set.rawValue][kind.rawValue]
                for row in try XCTUnwrap(rows.elements).reversed() { try tx.write(kind, row) }
            }
        }
    }

    func testPhoneSnapshotFromSQLiteMatchesWeb() async throws {
        for name in ["backup-phone-v1", "backup-merge-restore"] {
            let fixture = try Fixture.load(name)
            let step = fixture.actions[0]
            let store = try WorkoutStore(url: temporaryURL())
            try await seed(store, fixture.initial)
            try await store.command(in: .local) { tx in
                let id = try XCTUnwrap(fixture.initial["space"]["programs"].elements?.first?.id.string)
                try tx.settle(.programs, id: id, pending: 1, refused: "synthetic")
                try tx.setCursor(.space, revision: 42, knownKinds: [.programs])
            }
            let bytes = try await store.exportPhoneBackup(in: .local, at: step.ms("at"))
            XCTAssertEqual(try JSON(json: bytes), step["result"])
        }
    }
}
