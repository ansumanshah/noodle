import Foundation
import LocalAuthentication
import Security

/// A SOCKS password the user keeps in the login Keychain as an internet password (server, port, account).
/// Never prompts: an item that needs approval reads as missing.
public enum KeychainProxyPassword {
    public static func lookup(_ proxy: SocksProxy) -> String? {
        guard let user = proxy.user else { return nil }
        let context = LAContext()
        context.interactionNotAllowed = true
        let query: [String: Any] = [
            kSecClass as String: kSecClassInternetPassword,
            kSecAttrServer as String: proxy.host,
            kSecAttrPort as String: proxy.port,
            kSecAttrAccount as String: user,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseAuthenticationContext as String: context,
        ]
        var item: CFTypeRef?
        // errSecInteractionNotAllowed (an item that needs approval) lands in the guard and reads as no password.
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
