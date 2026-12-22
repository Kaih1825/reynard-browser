//
//  BitwardenBiometricsBridge.swift
//  Reynard
//
//  Answers the Bitwarden extension the way its desktop app would, so that it can
//  offer biometric unlock. The encrypted channel is Bitwarden's own bitwarden-ipc
//  (GPL-3.0-only OR LicenseRef-Bitwarden-SDK).
//

import Foundation
import GeckoView
import LocalAuthentication
import Security

extension Notification.Name {
    static let addonBackgroundDidReload = Notification.Name("AddonBackgroundDidReload")
}

@MainActor
final class BitwardenBiometricsBridge {
    static let shared = BitwardenBiometricsBridge()
    
    // Only the official extension is ever answered.
    static let extensionID = "{446900e4-71c2-419f-a6a7-df9c091e268b}"
    private static let nativeApp = "com.8bit.bitwarden"
    
    private var connections: [Int64: BitwardenConnection] = [:]
    private var hasConnected = false
    
    func accept(_ port: AddonPort) {
        guard port.sender.extensionID == Self.extensionID,
              port.name == Self.nativeApp,
              port.sender.environment == .extensionPage,
              let connection = BitwardenConnection(port: port) else {
            NSLog("BitwardenBridge: rejected a native port")
            port.disconnect()
            return
        }
        connection.onDisconnect = { [weak self] id in
            self?.connections.removeValue(forKey: id)
        }
        connections[port.id] = connection
        NSLog("BitwardenBridge: extension connected")
        port.postMessage(["command": "connected"])
        
        // A second connection means the background page reloaded, as it does after
        // locking. Pages still open have lost it; desktop Firefox closes them.
        if hasConnected, let host = port.sender.url.flatMap({ URL(string: $0) })?.host {
            NotificationCenter.default.post(name: .addonBackgroundDidReload, object: host)
        }
        hasConnected = true
    }
}

@MainActor
private final class BitwardenConnection: AddonPortDelegate {
    var onDisconnect: ((Int64) -> Void)?
    
    private let port: AddonPort
    private var bridge: OpaquePointer?
    
    init?(port: AddonPort) {
        self.port = port
        bridge = rbw_new(
            Unmanaged.passUnretained(self).toOpaque(),
            { context, json in
                guard let context, let json else { return }
                let connection = Unmanaged<BitwardenConnection>.fromOpaque(context).takeUnretainedValue()
                let text = String(cString: json)
                DispatchQueue.main.async { connection.post(text) }
            },
            { context, requestID, kind, userID in
                guard let context, let kind, let userID else { return }
                let connection = Unmanaged<BitwardenConnection>.fromOpaque(context).takeUnretainedValue()
                let request = String(cString: kind)
                let user = String(cString: userID)
                DispatchQueue.main.async { connection.answer(requestID, kind: request, userID: user) }
            }
        )
        guard bridge != nil else {
            return nil
        }
        port.delegate = self
    }
    
    deinit {
        if let bridge {
            rbw_free(bridge)
        }
    }
    
    func addonPort(_ port: AddonPort, didReceive message: Any) {
        guard let bridge,
              JSONSerialization.isValidJSONObject(message),
              let data = try? JSONSerialization.data(withJSONObject: message),
              let text = String(data: data, encoding: .utf8) else {
            NSLog("BitwardenBridge: unreadable message")
            return
        }
        _ = rbw_receive(bridge, text)
    }
    
    func addonPortDidDisconnect(_ port: AddonPort) {
        NSLog("BitwardenBridge: extension disconnected")
        onDisconnect?(port.id)
    }
    
    private func post(_ text: String) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
              let message = object as? [String: Any] else {
            return
        }
        port.postMessage(message)
    }
    
    private func answer(_ requestID: UInt64, kind: String, userID: String) {
        NSLog("BitwardenBridge: extension asked %@", kind)
        switch kind {
        case "status":
            reply(requestID, BitwardenKeyStore.status(userID: userID))
        case "unlock":
            authenticate(reason: NSLocalizedString("Unlock Bitwarden", comment: "")) { context in
                let key = context.flatMap { BitwardenKeyStore.load(userID: userID, context: $0) }
                NSLog("BitwardenBridge: unlock %@", key == nil ? "refused" : "returned a key")
                self.reply(requestID, key)
            }
        case "authenticate":
            authenticate(reason: NSLocalizedString("Confirm it’s you", comment: "")) { context in
                self.reply(requestID, context == nil ? "false" : "true")
            }
        default:
            reply(requestID, nil)
        }
    }
    
    private func authenticate(reason: String, completion: @escaping @MainActor (LAContext?) -> Void) {
        let context = LAContext()
        context.localizedFallbackTitle = ""
        context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { success, _ in
            DispatchQueue.main.async {
                completion(success ? context : nil)
            }
        }
    }
    
    private func reply(_ requestID: UInt64, _ value: String?) {
        guard let bridge else { return }
        rbw_reply(bridge, requestID, value)
    }
}

// The Bitwarden user key, readable only after Face ID or Touch ID and never leaving this device.
// Changing the enrolled biometrics discards it.
enum BitwardenKeyStore {
    private static let service = "com.minh-ton.Reynard.bitwarden-user-key"
    
    private static func query(userID: String) -> [String: Any] {
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: userID,
        ]
    }
    
    static func status(userID: String) -> String {
        guard LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else {
            return "HardwareUnavailable"
        }
        // Look for the item without prompting.
        let context = LAContext()
        context.interactionNotAllowed = true
        var item = query(userID: userID)
        item[kSecUseAuthenticationContext as String] = context
        let result = SecItemCopyMatching(item as CFDictionary, nil)
        return result == errSecSuccess || result == errSecInteractionNotAllowed ? "Available" : "NotEnabled"
    }
    
    static func load(userID: String, context: LAContext) -> String? {
        var item = query(userID: userID)
        item[kSecUseAuthenticationContext as String] = context
        item[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            NSLog("BitwardenBridge: keychain read failed %d", status)
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
    
    // Whether any account has a key here. Never prompts.
    static var hasKey: Bool {
        let context = LAContext()
        context.interactionNotAllowed = true
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseAuthenticationContext as String: context,
        ]
        let result = SecItemCopyMatching(item as CFDictionary, nil)
        return result == errSecSuccess || result == errSecInteractionNotAllowed
    }
    
    static func removeAll() {
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        SecItemDelete(item as CFDictionary)
    }
    
    @discardableResult
    static func save(_ key: String, userID: String) -> OSStatus {
        SecItemDelete(query(userID: userID) as CFDictionary)
        guard let access = SecAccessControlCreateWithFlags(
            nil,
            kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
            .biometryCurrentSet,
            nil
        ) else {
            return errSecParam
        }
        var item = query(userID: userID)
        item[kSecAttrAccessControl as String] = access
        item[kSecValueData as String] = Data(key.utf8)
        return SecItemAdd(item as CFDictionary, nil)
    }
}
