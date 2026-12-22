//
//  SyncSettings.swift
//  Reynard
//
//  Which parts of the Firefox account are synced on this phone.
//

import Foundation

enum SyncItem: String, CaseIterable {
    case bookmarks, history, tabs, passwords

    var title: String {
        switch self {
        case .bookmarks: return NSLocalizedString("Bookmarks", comment: "")
        case .history: return NSLocalizedString("History", comment: "")
        case .tabs: return NSLocalizedString("Open Tabs", comment: "")
        case .passwords: return NSLocalizedString("Passwords", comment: "")
        }
    }

    private var key: String { "FirefoxSync.item.\(rawValue)" }

    /// Passwords are only synced once asked for.
    var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? (self != .passwords) }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    static var enabled: [SyncItem] {
        allCases.filter(\.isEnabled)
    }
}
