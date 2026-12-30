import Foundation
import LocalAuthentication
import Security

/// One Keychain item per connection or tool. Keep the service stable so earlier saves remain accessible.
struct ToolServerSecrets: Sendable {
    var load: @Sendable (UUID) -> [String: String]
    /// An empty dictionary deletes the item.
    var save: @Sendable (UUID, [String: String]) throws -> Void
    /// Something is saved but cannot be read now, which is not the same as nothing.
    var isBlocked: @Sendable (UUID) -> Bool = { _ in false }

    private static let service = "dev.getnoodle.tools"
    private static let label = "Noodle"
    static let shared = forSession(ProcessInfo.processInfo.environment, persistent: .keychain)

    /// A background run with its own data directory must not open the user's login Keychain.
    static func forSession(_ environment: [String: String], persistent: Self) -> Self {
        guard environment["NOODLE_NO_ACTIVATE"] != nil,
              let home = environment["NOODLE_HOME"], !home.isEmpty else { return persistent }
        return .memory()
    }

    static func attributes(for data: Data) -> [String: Any] {
        [kSecValueData as String: data, kSecAttrLabel as String: label]
    }

    static func labelUpdate(for existing: String?) -> [String: Any]? {
        guard existing == "Noodle tools" else { return nil }
        return [kSecAttrLabel as String: label]
    }

    private static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id.uuidString]
    }

    static let keychain = ToolServerSecrets(load: { id in
        let context = LAContext()
        context.interactionNotAllowed = true
        var match = query(id)
        match[kSecUseAuthenticationContext as String] = context
        let ask = match.merging([kSecReturnData as String: true, kSecReturnAttributes as String: true,
                                 kSecMatchLimit as String: kSecMatchLimitOne]) { $1 }
        var item: CFTypeRef?
        guard SecItemCopyMatching(ask as CFDictionary, &item) == errSecSuccess,
              let fields = item as? [String: Any], let data = fields[kSecValueData as String] as? Data,
              let values = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        // Only relabel an item this app can already read. A denied rename must not break the connection.
        if let old = fields[kSecAttrLabel as String] as? String, let change = labelUpdate(for: old) {
            match[kSecAttrLabel as String] = old
            SecItemUpdate(match as CFDictionary, change as CFDictionary)
        }
        return values
    }, save: { id, values in
        guard !values.isEmpty else {
            let status = SecItemDelete(query(id) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw problem(status) }
            return
        }
        let fields = attributes(for: try JSONEncoder().encode(values))
        var status = SecItemUpdate(query(id) as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(id).merging(fields) { $1 }
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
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
