// 自动化指令 · Keychain

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

/// 后台读取钥匙串时临时关闭系统授权框。ad-hoc 重签后 macOS 会把旧条目的
/// ACL 当作未知应用，SecItemCopyMatching 会弹登录钥匙串密码框；自动刷新
/// 建议属于后台行为，必须静默失败，不能打断用户。
private enum KeychainInteraction {
    private static let lock = NSLock()
    private static var suppressionDepth = 0
    private static var previousState = true

    static func silently<T>(_ body: () -> T) -> T {
        lock.lock()
        if suppressionDepth == 0 {
            var state: DarwinBoolean = true
            SecKeychainGetUserInteractionAllowed(&state)
            previousState = state.boolValue
            SecKeychainSetUserInteractionAllowed(false)
        }
        suppressionDepth += 1
        lock.unlock()
        defer {
            lock.lock()
            suppressionDepth -= 1
            if suppressionDepth == 0 {
                SecKeychainSetUserInteractionAllowed(previousState)
            }
            lock.unlock()
        }
        return body()
    }
}

/// 读取单个钥匙串条目；`silently` 为真时不会弹出系统授权框。
private func keychainData(_ attrs: [String: Any], silently: Bool) -> Data? {
    var item: CFTypeRef?
    let status: OSStatus
    if silently {
        status = KeychainInteraction.silently {
            SecItemCopyMatching(attrs as CFDictionary, &item)
        }
    } else {
        status = SecItemCopyMatching(attrs as CFDictionary, &item)
    }
    guard status == errSecSuccess, let data = item as? Data else { return nil }
    return data
}

enum KeychainStore {
    private static let service = "com.automationcommands.deepseek"
    private static let account = "api-key"
    private static let cacheLock = NSLock()
    private static var cachedKey: String?

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    static func save(_ value: String) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let ok = SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
        if ok {
            storeCache(value)
            AIAdviceCache.writeWidgetKey(value)
        } else {
            storeCache(nil)
        }
        return ok
    }

    /// 用户主动操作（设置页、点击 AI 功能）时使用，允许系统授权框。
    /// 一旦读到就缓存，后续自动建议刷新不会再访问钥匙串。
    static func read() -> String? {
        if let key = cache() {
            AIAdviceCache.writeWidgetKey(key)
            return key
        }
        guard let value = readFromKeychain(silently: false) else { return nil }
        storeCache(value)
        AIAdviceCache.writeWidgetKey(value)
        return value
    }

    /// 自动建议刷新等后台路径使用，绝不弹出系统授权框。
    static func readSilently() -> String? {
        if let key = cache() {
            AIAdviceCache.writeWidgetKey(key)
            return key
        }
        guard let value = readFromKeychain(silently: true) else { return nil }
        storeCache(value)
        AIAdviceCache.writeWidgetKey(value)
        return value
    }

    private static func readFromKeychain(silently: Bool) -> String? {
        var attrs = query
        attrs[kSecReturnData as String] = true
        attrs[kSecMatchLimit as String] = kSecMatchLimitOne
        guard let data = keychainData(attrs, silently: silently) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
        storeCache(nil)
        AIAdviceCache.removeWidgetKey()
    }

    private static func cache() -> String? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cachedKey
    }

    private static func storeCache(_ value: String?) {
        cacheLock.lock()
        cachedKey = value
        cacheLock.unlock()
    }
}

enum CourseImportKeychain {
    private static let service = "com.automationcommands.course-import"
    private static let account = "password"
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
    static func save(_ value: String) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
    }
    static func read() -> String? {
        var attrs = query
        attrs[kSecReturnData as String] = true
        attrs[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(attrs as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func delete() { SecItemDelete(query as CFDictionary) }

    /// 首次启动的旧数据清理是后台行为，不能弹授权框。
    static func deleteSilently() {
        KeychainInteraction.silently { SecItemDelete(query as CFDictionary) }
    }
}

enum CourseImportSessionKeychain {
    private static let service = "com.automationcommands.course-import-session"
    private static let account = "cookie"
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }
    static func save(_ value: String) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
    }
    static func read() -> String? {
        var attrs = query
        attrs[kSecReturnData as String] = true
        attrs[kSecMatchLimit as String] = kSecMatchLimitOne
        guard let data = keychainData(attrs, silently: false) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// 启动时的自动读取不能弹钥匙串授权框。
    static func readSilently() -> String? {
        var attrs = query
        attrs[kSecReturnData as String] = true
        attrs[kSecMatchLimit as String] = kSecMatchLimitOne
        guard let data = keychainData(attrs, silently: true) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete() { SecItemDelete(query as CFDictionary) }
}

enum PlatformCredentialKeychain {
    private static let service = "com.automationcommands.platform-credentials"
    static func save(_ value: String, for account: String) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        var attrs = base
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
    }
    static func read(_ account: String) -> String? {
        let attrs: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(attrs as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func delete(_ account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }

    static func deleteSilently(_ account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        KeychainInteraction.silently { SecItemDelete(q as CFDictionary) }
    }
}
