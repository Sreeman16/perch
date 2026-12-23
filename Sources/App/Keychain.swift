import OpenDirectory
import Security
import SwiftUI

/// Values in the login keychain, readable only by Perch.
enum Vault {
    static var prefix = "local.perch."  // the tests use their own
    private static func query(_ n: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: prefix + n, kSecAttrAccount: "perch"]
    }
    static func get(_ n: String) -> Data? {
        var q = query(n)
        var r: CFTypeRef?
        q[kSecReturnData] = true
        return SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess ? r as? Data : nil
    }
    static func has(_ n: String) -> Bool { SecItemCopyMatching(query(n) as CFDictionary, nil) == errSecSuccess }
    @discardableResult static func set(_ n: String, _ d: Data) -> Bool {
        let s = SecItemUpdate(query(n) as CFDictionary, [kSecValueData: d] as CFDictionary)
        if s == errSecSuccess { return true }
        guard s == errSecItemNotFound else { return false }
        var q = query(n)
        q[kSecValueData] = d
        q[kSecAttrLabel] = "\(appName) \(n)"
        q[kSecAttrSynchronizable] = false
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
    static func remove(_ n: String) { SecItemDelete(query(n) as CFDictionary) }
}
