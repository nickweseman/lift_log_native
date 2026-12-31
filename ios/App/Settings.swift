import Foundation
import LiftLogCore
import Security

/// Server address and sync code, in the Keychain of this phone only.
@MainActor
enum Settings {
    nonisolated static let didChange = Notification.Name("LiftLogSettingsDidChange")

    #if DEBUG
    static let allowLocalHTTP = true
    private static var testValues: [String: String] = {
        let env = ProcessInfo.processInfo.environment
        guard let server = env["LIFTLOG_TEST_SERVER"] else { return [:] }
        return ["server": server, "sync-code": env["LIFTLOG_TEST_CODE"] ?? ""]
    }()
    #else
    static let allowLocalHTTP = false
    private static var testValues: [String: String] = [:]
    #endif

    static var server: String? { read("server") }
    static var code: String? { read("sync-code") }

    static func setServer(_ value: String) throws { try write("server", value) }
    static func setCode(_ value: String) throws { try write("sync-code", value) }

    static var haptics: Bool {
        get { UserDefaults.standard.object(forKey: "haptics") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "haptics") }
    }

    static var allowanceSetup: TimeInterval {
        get {
            guard let value = UserDefaults.standard.object(forKey: "allowanceSetup") as? Double else {
                return SetAllowance.defaultSetup
            }
            return SetAllowance(setupSeconds: value, perRepSeconds: 0).setupSeconds
        }
        set {
            UserDefaults.standard.set(SetAllowance(setupSeconds: newValue, perRepSeconds: 0).setupSeconds, forKey: "allowanceSetup")
        }
    }

    static var allowancePerRep: TimeInterval {
        get {
            guard let value = UserDefaults.standard.object(forKey: "allowancePerRep") as? Double else {
                return SetAllowance.defaultPerRep
            }
            return SetAllowance(setupSeconds: 0, perRepSeconds: value).perRepSeconds
        }
        set {
            UserDefaults.standard.set(SetAllowance(setupSeconds: 0, perRepSeconds: newValue).perRepSeconds, forKey: "allowancePerRep")
        }
    }

    static var allowance: SetAllowance {
        SetAllowance(setupSeconds: allowanceSetup, perRepSeconds: allowancePerRep)
    }

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "liftlog", kSecAttrAccount as String: account]
    }

    private static func read(_ account: String) -> String? {
        if let value = testValues[account] { return value }
        var search = query(account)
        search[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func write(_ account: String, _ value: String) throws {
        defer { NotificationCenter.default.post(name: didChange, object: nil) }
        SecItemDelete(query(account) as CFDictionary)
        guard !value.isEmpty else { return }
        var item = query(account)
        item[kSecValueData as String] = Data(value.utf8)
        // Readable after the first unlock, so a save can finish while the phone is locked.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: "Keychain error \(status)"])
        }
    }
}
