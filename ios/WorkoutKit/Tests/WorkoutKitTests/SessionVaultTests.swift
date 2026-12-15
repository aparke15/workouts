import XCTest
import Security
@testable import WorkoutSync

final class SessionVaultTests: XCTestCase {
    private func roundTrip(_ first: KeychainSessionVault, _ second: KeychainSessionVault) throws {
        defer { try? first.remove(); try? second.remove() }
        let a = Data(UUID().uuidString.utf8), b = Data(UUID().uuidString.utf8)
        guard try first.load() == nil else { return XCTFail("unexpected test item") }
        try first.save(a)
        XCTAssertTrue(try first.load() == a)
        XCTAssertNil(try second.load())
        try second.save(a)
        try first.save(b)
        XCTAssertTrue(try first.load() == b)
        try first.remove()
        try first.remove()
        XCTAssertNil(try first.load())
        XCTAssertTrue(try second.load() == a)
        try second.remove()
    }

    func testSessionProtectedKeychainRoundTripOrUnsignedDenial() throws {
        let first = KeychainSessionVault(namespace: UUID())
        do {
            try roundTrip(first, KeychainSessionVault(namespace: UUID()))
        } catch let failure as KeychainSessionVault.Failure where failure.status == errSecMissingEntitlement {
            // An unsigned test host cannot use the protected Keychain.
            // Never substitute memory or the user's login keychain.
            XCTAssertThrowsError(try first.save(Data(UUID().uuidString.utf8))) {
                XCTAssertEqual(($0 as? KeychainSessionVault.Failure)?.status, errSecMissingEntitlement)
            }
            print("S5 protected Keychain unavailable to unsigned host, write denied")
        }
    }

    #if os(macOS) && DEBUG
    func testSessionTemporaryKeychainRoundTripAndIsolation() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "synthetic.keychain")
        var reference: SecKeychain?
        let password = UUID().uuidString
        let status = SecKeychainCreate(file.path, UInt32(password.utf8.count), password, false, nil, &reference)
        guard status == errSecSuccess, let reference else { return XCTFail("temporary Keychain creation failed \(status)") }
        defer { XCTAssertEqual(SecKeychainDelete(reference), errSecSuccess) }
        // The same immutable reference scopes every test Security call.
        final class Temporary: @unchecked Sendable {
            let keychain: SecKeychain
            init(_ ref: SecKeychain) { keychain = ref }
        }
        let temporary = Temporary(reference)
        func vault() -> KeychainSessionVault {
            var item = KeychainSessionVault(namespace: UUID())
            item.isolatedTestQueries = { fields, adding in
                fields[kSecUseDataProtectionKeychain as String] = nil
                fields[kSecAttrSynchronizable as String] = nil
                if adding { fields[kSecUseKeychain as String] = temporary.keychain }
                else { fields[kSecMatchSearchList as String] = [temporary.keychain] }
            }
            return item
        }
        try roundTrip(vault(), vault())
        try await exerciseTemporaryVault(vault(), url: directory.appending(path: "store.sqlite"))
    }
    #endif
}
