//
//  PasskeyPolicyController.swift
//  Reynard
//

import GeckoView

/// What websites are told when they ask whether this device can use passkeys.
enum PasskeyMode: String, CaseIterable {
    case automatic
    case enabled
    case disabled
    
    var title: String {
        switch self {
        case .automatic:
            return NSLocalizedString("Automatic (follows password manager extensions)", comment: "")
        case .enabled:
            return NSLocalizedString("Always supported", comment: "")
        case .disabled:
            return NSLocalizedString("Never supported", comment: "")
        }
    }
}

enum PasskeyPolicyController {
    // Extensions cannot declare in their manifest that they provide passkeys.
    // Only Bitwarden has been tried in Reynard; others need "enabled" mode.
    private static let providerIDs: Set<String> = [
        "{446900e4-71c2-419f-a6a7-df9c091e268b}", // Bitwarden
    ]
    
    static func apply() {
        let available: Bool
        switch Prefs.BrowsingSettings.passkeyMode {
        case .automatic:
            available = Prefs.BrowsingSettings.passkeyProviderDetected
        case .enabled:
            available = true
        case .disabled:
            available = false
        }
        GeckoRuntime.setDefaultPrefs(["reynard.webauthn.platform_authenticator": available])
    }
    
    static func refresh() {
        Task { @MainActor in
            guard let addons = try? await AddonRuntime.shared.list() else {
                return
            }
            Prefs.BrowsingSettings.passkeyProviderDetected = addons.contains {
                $0.metaData.enabled && providerIDs.contains($0.id)
            }
            apply()
        }
    }
}
