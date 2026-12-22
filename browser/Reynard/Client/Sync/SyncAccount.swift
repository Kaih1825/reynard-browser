//
//  SyncAccount.swift
//  Reynard
//
//  A Firefox account, backed by Mozilla's own fxa_client component.
//  EXPERIMENTAL: never exercised against a signed-in account.
//

import Foundation
import MozillaSync
import Security
import UIKit

final class SyncAccount: @unchecked Sendable {
    static let shared = SyncAccount()

    enum Failure: LocalizedError {
        case unexpectedState(String)
        case missingSyncKey

        var errorDescription: String? {
            switch self {
            case .unexpectedState(let state):
                return "Unexpected account state: \(state)"
            case .missingSyncKey:
                return "The account did not provide a sync key"
            }
        }
    }

    // Firefox for iOS's OAuth client. Mozilla may refuse it for other apps.
    private static let clientID = "1b1a3e44c54fbb58"
    private static let redirectURI = "urn:ietf:wg:oauth:2.0:oob:oauth-redirect-webchannel"
    private static let oldSyncScope = "https://identity.mozilla.com/apps/oldsync"
    private static let keychainService = "com.minh-ton.Reynard.FirefoxAccount"

    /// Every account call goes through here: the Rust calls block on the network.
    private let queue = DispatchQueue(label: "com.minh-ton.Reynard.SyncAccount")
    private var account: FirefoxAccount?
    private var state: FxaState = .uninitialized

    let deviceName = "Reynard (\(UIDevice.current.model))"

    private init() {}

    // MARK: - State

    /// Calls `completion` on the main queue with the account email, or nil when signed out.
    func loadStatus(_ completion: @escaping @MainActor (Result<String?, Error>) -> Void) {
        perform(completion) { account in
            guard self.state == .connected || self.state == .authIssues else {
                return nil
            }
            return (try? account.getProfile(ignoreCache: false).email) ?? "Firefox"
        }
    }

    // MARK: - Sign In

    func beginSignIn(_ completion: @escaping @MainActor (Result<URL, Error>) -> Void) {
        perform(completion) { account in
            if case .authenticating = self.state {
                self.state = try account.processEvent(event: .cancelOAuthFlow)
            }
            self.state = try account.processEvent(event: .beginOAuthFlow(
                service: "sync",
                scopes: ["profile", Self.oldSyncScope],
                entrypoint: "reynard"
            ))
            guard case let .authenticating(oauthURL, _) = self.state, let url = URL(string: oauthURL) else {
                throw Failure.unexpectedState("\(self.state)")
            }
            return url
        }
    }

    func handleWebChannelLogin(_ json: String) {
        queue.async {
            try? self.account?.handleWebChannelLogin(jsonPayload: json)
            self.save()
        }
    }

    func finishSignIn(code: String, state: String, _ completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        perform(completion) { account in
            self.state = try account.processEvent(event: .completeOAuthFlow(code: code, state: state))
            guard self.state == .connected else {
                throw Failure.unexpectedState("\(self.state)")
            }
        }
    }

    func signOut(_ completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        perform(completion) { account in
            account.disconnect()
            self.account = nil
            self.state = .uninitialized
            SecItemDelete(self.keychainQuery() as CFDictionary)
        }
    }

    // MARK: - Sync Authorization

    /// Must not be called on the main thread.
    func syncAuthorization() throws -> (info: SyncAuthInfo, deviceID: String) {
        try queue.sync {
            let account = try restoredAccount()
            let token = try account.getAccessToken(scope: Self.oldSyncScope, useCache: true)
            guard let key = token.key else {
                throw Failure.missingSyncKey
            }
            let server = try account.getTokenServerEndpointUrl()
            let tokenServer = (URL(string: server)?.appendingPathComponent("1.0/sync/1.5").absoluteString) ?? server
            let deviceID = try account.getCurrentDeviceId()
            save()
            return (SyncAuthInfo(kid: key.kid, fxaAccessToken: token.token, syncKey: key.k, tokenserverUrl: tokenServer), deviceID)
        }
    }

    /// IDs and names of the account's other devices, or nil if the list is unavailable.
    /// Must not be called on the main thread.
    func otherDevices() -> Set<String>? {
        queue.sync {
            guard let devices = try? restoredAccount().getDevices(ignoreCache: false) else {
                return nil
            }
            let others = devices.filter { !$0.isCurrentDevice }
            return Set(others.map(\.id) + others.map(\.displayName))
        }
    }

    // MARK: - Plumbing

    private func perform<Value>(
        _ completion: @escaping @MainActor (Result<Value, Error>) -> Void,
        _ work: @escaping (FirefoxAccount) throws -> Value
    ) {
        queue.async {
            let result = Result { try work(self.restoredAccount()) }
            self.save()
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    private func restoredAccount() throws -> FirefoxAccount {
        if let account {
            return account
        }

        // Required once before any component that uses NSS.
        MozillaSync.initialize()
        Viaduct.shared.initialize(userAgent: "Reynard/1.0 (iOS)")
        let config = FxaConfig(
            server: .release,
            clientId: Self.clientID,
            redirectUri: Self.redirectURI,
            tokenServerUrlOverride: nil
        )
        let restored = loadSaved().flatMap { try? FirefoxAccount.fromJson(data: $0) }
        let account = restored ?? FirefoxAccount(config: config)
        state = try account.processEvent(event: .initialize(deviceConfig: DeviceConfig(
            name: deviceName,
            deviceType: UIDevice.current.userInterfaceIdiom == .pad ? .tablet : .mobile,
            capabilities: []
        )))
        self.account = account
        return account
    }

    // MARK: - Keychain

    private func keychainQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: "state",
        ]
    }

    private func save() {
        guard let json = try? account?.toJson(), let data = json.data(using: .utf8) else {
            return
        }

        let update = [kSecValueData as String: data]
        if SecItemUpdate(keychainQuery() as CFDictionary, update as CFDictionary) == errSecItemNotFound {
            var item = keychainQuery()
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(item as CFDictionary, nil)
        }
    }

    private func loadSaved() -> String? {
        var query = keychainQuery()
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
