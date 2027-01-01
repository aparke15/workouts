import Foundation
import Security

/// Package-only. A vault belongs to a single local installation and server.
/// Tests allocate a unique namespace and never inspect another item.
package protocol SessionVault: Sendable {
    func load() throws -> Data?
    func save(_ bytes: Data) throws
    func remove() throws
}

package struct KeychainSessionVault: SessionVault {
    private let namespace: UUID
    package init(namespace: UUID) { self.namespace = namespace }

    #if os(macOS) && DEBUG
    // Unsigned package tests can direct Security to a disposable file
    // keychain. The ordinary adapter always requests data protection.
    var isolatedTestQueries: (@Sendable (inout [String: Any], Bool) -> Void)?
    #endif

    private func query(adding: Bool = false) -> [String: Any] {
        var fields: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "dev.integratedsoftware.workoutguy.session." + namespace.uuidString,
            kSecAttrAccount as String: "current",
            kSecAttrSynchronizable as String: false,
        ]
        #if os(macOS)
        fields[kSecUseDataProtectionKeychain as String] = true
        #if DEBUG
        isolatedTestQueries?(&fields, adding)
        #endif
        #endif
        return fields
    }

    struct Failure: Error { let status: OSStatus }

    package func load() throws -> Data? {
        var lookup = query()
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = result as? Data else { throw Failure(status: status) }
        return bytes
    }

    package func save(_ bytes: Data) throws {
        var fields: [String: Any] = [
            kSecValueData as String: bytes,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        #if os(macOS) && DEBUG
        if isolatedTestQueries != nil { fields.removeValue(forKey: kSecAttrAccessible as String) }
        #endif
        let match = query()
        var status = SecItemUpdate(match as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(adding: true).merging(fields) { _, value in value } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    package func remove() throws {
        let status = SecItemDelete(query() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}
