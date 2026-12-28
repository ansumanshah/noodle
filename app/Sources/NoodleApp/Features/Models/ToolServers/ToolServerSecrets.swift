import Foundation
import LocalAuthentication
import Security

/// A server's environment values, one Keychain item per server. They never go into Noodle's files, logs or the clipboard.
/// Never prompts: an item that needs approval reads as missing, and the page asks for the values again.
struct ToolServerSecrets: Sendable {
    var load: @Sendable (UUID) -> [String: String]
    /// An empty dictionary deletes the item.
    var save: @Sendable (UUID, [String: String]) throws -> Void
    /// Something is saved but cannot be read now, which is not the same as nothing.
    var isBlocked: @Sendable (UUID) -> Bool = { _ in false }

    private static let service = "dev.getnoodle.tools"

    private static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id.uuidString]
    }

    static let keychain = ToolServerSecrets(load: { id in
        let context = LAContext()
        context.interactionNotAllowed = true
        let ask = query(id).merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
                                     kSecUseAuthenticationContext as String: context]) { $1 }
        var item: CFTypeRef?
        guard SecItemCopyMatching(ask as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }, save: { id, values in
        guard !values.isEmpty else {
            let status = SecItemDelete(query(id) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw problem(status) }
            return
        }
        let data = try JSONEncoder().encode(values)
        var status = SecItemUpdate(query(id) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            let item = query(id).merging([kSecValueData as String: data, kSecAttrLabel as String: "Noodle tools",
                                          kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw problem(status) }
    }, isBlocked: { id in
        let context = LAContext()
        context.interactionNotAllowed = true
        let status = SecItemCopyMatching(query(id).merging([kSecReturnData as String: true, kSecUseAuthenticationContext as String: context]) { $1 } as CFDictionary, nil)
        return status != errSecSuccess && status != errSecItemNotFound
    })
    private static func problem(_ status: OSStatus) -> ToolServerProblem {
        let reason = SecCopyErrorMessageString(status, nil) as String? ?? "\(status)"
        return ToolServerProblem(String(localized: "The values could not be saved in the Keychain (\(reason))."))
    }

    /// For tests and the demo: in memory.
    static func memory() -> ToolServerSecrets {
        final class Box: @unchecked Sendable { let lock = NSLock(); var values: [UUID: [String: String]] = [:] }
        let box = Box()
        return .init(load: { id in box.lock.withLock { box.values[id] ?? [:] } }, save: { id, values in box.lock.withLock { box.values[id] = values } })
    }
}
