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

@MainActor
final class BitwardenBiometricsBridge {
    static let shared = BitwardenBiometricsBridge()
    
    // Only the official extension is ever answered.
    private static let extensionID = "{446900e4-71c2-419f-a6a7-df9c091e268b}"
    private static let nativeApp = "com.8bit.bitwarden"
    
    private var connections: [Int64: BitwardenConnection] = [:]
    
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
    
    // Unlocking needs a stored user key, which is not implemented yet.
    private func answer(_ requestID: UInt64, kind: String, userID: String) {
        guard let bridge else { return }
        NSLog("BitwardenBridge: extension asked %@", kind)
        switch kind {
        case "status":
            rbw_reply(bridge, requestID, "NotEnabled")
        default:
            rbw_reply(bridge, requestID, nil)
        }
    }
}
