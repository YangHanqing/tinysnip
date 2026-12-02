import Foundation
import LocalAuthentication
import Security

/// Stores AI translation API keys in the macOS Keychain, bound to the exact endpoint URL
/// so changing the base URL never silently sends an existing key to a different host.
enum TranslationKeychain {
    private static func query(endpoint: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "cn.hqyang.TinySnip") + ".translation",
            kSecAttrAccount as String: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        ]
    }

    /// Checks presence without loading the secret or showing authentication UI.
    static func contains(endpoint: String) throws -> Bool {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        var q = query(endpoint: trimmed)
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        let context = LAContext()
        context.interactionNotAllowed = true
        q[kSecUseAuthenticationContext as String] = context
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw AITranslationError.keychain }
        return true
    }

    static func read(endpoint: String) throws -> String {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var q = query(endpoint: trimmed)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess,
              let data = item as? Data,
              let key = String(data: data, encoding: .utf8) else {
            throw AITranslationError.keychain
        }
        return key
    }

    static func save(_ key: String, endpoint: String) throws {
        let trimmedEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEndpoint.isEmpty else { return }
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let q = query(endpoint: trimmedEndpoint)
        if trimmedKey.isEmpty {
            let status = SecItemDelete(q as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw AITranslationError.keychain
            }
            return
        }
        let value = [kSecValueData as String: Data(trimmedKey.utf8)]
        var status = SecItemUpdate(q as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            var item = q.merging(value) { _, new in new }
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw AITranslationError.keychain
        }
    }

    static func containsInBackground(endpoint: String) async throws -> Bool {
        try await Task.detached(priority: .userInitiated) {
            try contains(endpoint: endpoint)
        }.value
    }

    static func readInBackground(endpoint: String) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            try read(endpoint: endpoint)
        }.value
    }

    static func saveInBackground(_ key: String, endpoint: String) async throws {
        try await Task.detached(priority: .userInitiated) {
            try save(key, endpoint: endpoint)
        }.value
    }
}
