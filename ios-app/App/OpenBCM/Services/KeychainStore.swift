// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Security

/// Mailbox passwords, one generic-password item per mailbox profile. They
/// stay on this device and are not part of backups to other devices.
enum KeychainStore {
    private static let service = "de.dl4ste.openbcm.password"

    /// Further secrets of a profile, kept apart from its login password.
    enum Item: String {
        /// The mailbox's sysop password (`passwd.bcm`).
        case sysop
        /// TTY password for the telnet port, if not the login password.
        case tty
    }

    static func secret(_ item: Item, for id: UUID) -> String? {
        password(account: "\(item.rawValue)-\(id.uuidString)")
    }

    static func setSecret(_ value: String, _ item: Item, for id: UUID) {
        let account = "\(item.rawValue)-\(id.uuidString)"
        if value.isEmpty { delete(account: account) } else { set(value, account: account) }
    }

    static func deleteSecrets(for id: UUID) {
        delete(account: "\(Item.sysop.rawValue)-\(id.uuidString)")
        delete(account: "\(Item.tty.rawValue)-\(id.uuidString)")
    }

    static func password(for id: UUID) -> String? {
        password(account: id.uuidString)
    }

    static func setPassword(_ password: String, for id: UUID) {
        set(password, account: id.uuidString)
    }

    static func deletePassword(for id: UUID) {
        delete(account: id.uuidString)
    }

    private static func password(account: String) -> String? {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func set(_ password: String, account: String) {
        let data = Data(password.utf8)
        let update: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(baseQuery(account) as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery(account)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    private static func delete(account: String) {
        SecItemDelete(baseQuery(account) as CFDictionary)
    }

    private static func baseQuery(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
