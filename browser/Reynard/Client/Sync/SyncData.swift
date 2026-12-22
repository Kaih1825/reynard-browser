//
//  SyncData.swift
//  Reynard
//
//  The synced copy of bookmarks, history and tabs, kept apart from Reynard's own
//  stores: BookmarkStore and HistoryStore are never written from here.
//

import Foundation
import MozillaSync
import SQLite3
import Security

struct SyncedLink {
    let title: String
    let url: URL
}

struct SyncedDevice {
    let name: String
    let lastActive: Date
    let tabs: [SyncedLink]
}

indirect enum SyncedBookmarkNode {
    case folder(title: String, children: [SyncedBookmarkNode])
    case link(SyncedLink)

    var links: [SyncedLink] {
        switch self {
        case .folder(_, let children): return children.flatMap(\.links)
        case .link(let link): return [link]
        }
    }
}

struct SyncedVisit {
    let link: SyncedLink
    let date: Date
}

struct SyncedContent {
    var devices: [SyncedDevice] = []
    var bookmarks: [SyncedBookmarkNode] = []
    var history: [SyncedVisit] = []
}

extension Notification.Name {
    static let syncedContentDidChange = Notification.Name("FirefoxSync.contentDidChange")
}

struct ImportSummary {
    var bookmarks = 0
    var visits = 0
    var backupName = ""
}

final class SyncData: @unchecked Sendable {
    static let shared = SyncData()

    private enum Keys {
        static let persistedState = "FirefoxSync.persistedState"
        static let importedVisitDate = "FirefoxSync.importedVisitDate"
        static let lastSync = "FirefoxSync.lastSync"
        static let uploadedBookmarks = "FirefoxSync.uploadedBookmarks"
        static let hasBackup = "FirefoxSync.hasBackup"
    }

    private static let passwordKeyService = "com.minh-ton.Reynard.SyncedPasswords"

    private let queue = DispatchQueue(label: "com.minh-ton.Reynard.SyncData")
    private let fileManager = FileManager.default
    private var places: PlacesAPI?
    private var tabs: TabsStore?
    private var logins: LoginStore?
    private let manager = SyncManager()
    private var isAutoSyncing = false
    /// Devices that have not been used for this long are left out of the tab list.
    private static let deviceActivityWindow: TimeInterval = 30 * 24 * 60 * 60

    private var applicationSupport: URL {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    private var directory: URL {
        applicationSupport.appendingPathComponent("FirefoxSync", isDirectory: true)
    }

    private init() {}

    // MARK: - Public

    /// True once a sync has completed, until sign-out.
    var isActive: Bool {
        UserDefaults.standard.string(forKey: Keys.persistedState) != nil
    }

    /// Syncs in the background when a screen showing synced data appears.
    @MainActor
    func syncIfStale() {
        guard isActive, !isAutoSyncing,
              Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: Keys.lastSync) > 300 else {
            return
        }
        isAutoSyncing = true
        sync(localTabs: FirefoxSyncViewController.openTabs()) { [weak self] _ in
            self?.isAutoSyncing = false
        }
    }

    func content(_ completion: @escaping @MainActor (Result<SyncedContent, Error>) -> Void) {
        run(completion) { try self.loadContent() }
    }

    /// Uploads the given tabs, then merges bookmarks, history and tabs with the server.
    func sync(localTabs: [SyncedLink], _ completion: @escaping @MainActor (Result<String, Error>) -> Void) {
        run(completion) {
            try self.open()
            guard let places = self.places, let tabs = self.tabs else {
                return ""
            }

            let authorization = try SyncAccount.shared.syncAuthorization()
            let items = SyncItem.enabled
            guard !items.isEmpty else {
                return ""
            }
            let engines = items.map(\.rawValue)
            // Bookmarks and history added on this device since the last sync.
            try self.addLocalChanges()
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            tabs.setLocalTabs(remoteTabs: localTabs.map {
                RemoteTabRecord(title: $0.title, urlHistory: [$0.url.absoluteString], icon: nil, lastUsed: now)
            })
            places.registerWithSyncManager()
            tabs.registerWithSyncManager()
            var encryptionKeys: [String: String] = [:]
            if SyncItem.passwords.isEnabled {
                let key = try Self.passwordKey()
                try self.openPasswords(key: key).registerWithSyncManager()
                encryptionKeys["passwords"] = key
            }

            let result = try self.manager.sync(params: SyncParams(
                reason: .user,
                engines: .some(engines: engines),
                // Keeps the account's choice of engines for other devices untouched.
                engineChoicesModel: .device,
                enabledEngines: engines,
                localEncryptionKeys: encryptionKeys,
                authInfo: authorization.info,
                persistedState: UserDefaults.standard.string(forKey: Keys.persistedState),
                deviceSettings: DeviceSettings(
                    fxaDeviceId: authorization.deviceID,
                    name: SyncAccount.shared.deviceName,
                    kind: .mobile
                )
            ))
            UserDefaults.standard.set(result.persistedState, forKey: Keys.persistedState)
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Keys.lastSync)
            self.notifyChange()

            let failures = result.failures.map { "\($0.key): \($0.value)" }.sorted()
            let done = result.successful.sorted().joined(separator: ", ")
            return ([done] + failures).filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }

    /// Copies Reynard's bookmarks and history into the synced copy, from a backup taken first.
    func importReynardData(_ completion: @escaping @MainActor (Result<ImportSummary, Error>) -> Void) {
        run(completion) {
            try self.open()
            return try self.addLocalChanges()
        }
    }

    /// Adds what is new in Reynard to the synced copy, reading from a snapshot of its databases.
    /// The first snapshot is kept as a backup; later ones are deleted.
    @discardableResult
    private func addLocalChanges() throws -> ImportSummary {
        let defaults = UserDefaults.standard
        let keepSnapshot = !defaults.bool(forKey: Keys.hasBackup)
        let snapshot = try backUpReynardData()
        defer {
            if !keepSnapshot {
                try? fileManager.removeItem(at: snapshot)
            }
        }
        var summary = ImportSummary()
        summary.backupName = keepSnapshot ? snapshot.lastPathComponent : ""
        if SyncItem.bookmarks.isEnabled {
            summary.bookmarks = try importBookmarks(from: snapshot.appendingPathComponent("Bookmarks"))
        }
        if SyncItem.history.isEnabled {
            summary.visits = try importHistory(from: snapshot.appendingPathComponent("History"))
        }
        defaults.set(true, forKey: Keys.hasBackup)
        return summary
    }

    /// Removes the synced copy (not Reynard's data, and not the backups).
    func erase() {
        queue.async {
            self.places = nil
            self.tabs = nil
            self.logins?.shutdown()
            self.logins = nil
            SecItemDelete(Self.passwordKeyQuery() as CFDictionary)
            for name in ["places.db", "places.db-wal", "places.db-shm", "tabs.db", "tabs.db-wal", "tabs.db-shm",
                         "logins.db", "logins.db-wal", "logins.db-shm"] {
                try? self.fileManager.removeItem(at: self.directory.appendingPathComponent(name))
            }
            UserDefaults.standard.removeObject(forKey: Keys.persistedState)
            UserDefaults.standard.removeObject(forKey: Keys.importedVisitDate)
            UserDefaults.standard.removeObject(forKey: Keys.uploadedBookmarks)
            UserDefaults.standard.removeObject(forKey: Keys.lastSync)
            self.notifyChange()
        }
    }

    // MARK: - Passwords

    func passwords(_ completion: @escaping @MainActor (Result<[SyncedPassword], Error>) -> Void) {
        run(completion) {
            try self.open()
            return try self.openPasswords(key: Self.passwordKey()).list()
                .map { SyncedPassword(site: $0.origin, username: $0.username, password: $0.password) }
                .sorted { ($0.site, $0.username) < ($1.site, $1.username) }
        }
    }

    private func openPasswords(key: String) -> LoginStore {
        if let logins {
            return logins
        }
        let store = createLoginStoreWithStaticKeyManager(
            path: directory.appendingPathComponent("logins.db").path,
            key: key
        )
        logins = store
        return store
    }

    private static func passwordKeyQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: passwordKeyService,
            kSecAttrAccount as String: "key",
        ]
    }

    /// The key the password database is encrypted with, made on first use and kept in the keychain.
    private static func passwordKey() throws -> String {
        var query = passwordKeyQuery()
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, let key = String(data: data, encoding: .utf8) {
            return key
        }
        // Any other failure must not replace a key that may still exist.
        guard status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        let key = try createKey()
        var item = passwordKeyQuery()
        item[kSecValueData as String] = Data(key.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(added))
        }
        return key
    }

    // MARK: - Storage

    private func run<Value>(
        _ completion: @escaping @MainActor (Result<Value, Error>) -> Void,
        _ work: @escaping () throws -> Value
    ) {
        queue.async {
            let result = Result(catching: work)
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    private func open() throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        if places == nil {
            places = try PlacesAPI(path: directory.appendingPathComponent("places.db").path)
        }
        if tabs == nil {
            tabs = TabsStore(path: directory.appendingPathComponent("tabs.db").path)
        }
    }

    private func loadContent() throws -> SyncedContent {
        try open()
        var content = SyncedContent()
        guard let places, let tabs else {
            return content
        }

        content.devices = loadDevices(from: tabs)
        let reader = try places.openReader()
        let roots: [(Guid, String)] = [
            (BookmarkRoots.ToolbarFolderGUID, NSLocalizedString("Bookmarks Toolbar", comment: "")),
            (BookmarkRoots.MenuFolderGUID, NSLocalizedString("Bookmarks Menu", comment: "")),
            (BookmarkRoots.UnfiledFolderGUID, NSLocalizedString("Other Bookmarks", comment: "")),
            (BookmarkRoots.MobileFolderGUID, NSLocalizedString("Mobile Bookmarks", comment: "")),
        ]
        content.bookmarks = try roots.compactMap { guid, title in
            guard let folder = try reader.getBookmarksTree(rootGUID: guid, recursive: true) as? BookmarkFolderData else {
                return nil
            }
            // The "Reynard" folder is the imported copy of bookmarks already on screen.
            let children = nodes(of: folder).filter { node in
                if guid == BookmarkRoots.MobileFolderGUID, case .folder("Reynard", _) = node {
                    return false
                }
                return true
            }
            return children.isEmpty ? nil : .folder(title: title, children: children)
        }
        let page = try reader.getVisitPageWithBound(
            bound: Int64(Date().timeIntervalSince1970 * 1000),
            offset: 0,
            count: 500,
            excludedTypes: VisitTransitionSet(0)
        )
        content.history = page.infos.compactMap { visit in
            URL(string: visit.url).map {
                SyncedVisit(
                    link: SyncedLink(title: visit.title ?? visit.url, url: $0),
                    date: Date(timeIntervalSince1970: Double(visit.timestamp) / 1000)
                )
            }
        }
        return content
    }

    private func nodes(of folder: BookmarkFolderData) -> [SyncedBookmarkNode] {
        (folder.children ?? []).compactMap { child in
            if let subfolder = child as? BookmarkFolderData {
                return .folder(title: subfolder.title, children: nodes(of: subfolder))
            }
            guard let item = child as? BookmarkItemData, let url = URL(string: item.url),
                  url.scheme?.hasPrefix("http") == true else {
                return nil
            }
            return .link(SyncedLink(title: item.title, url: url))
        }
    }

    /// Other devices that are still signed in to the account and were used recently, newest first.
    private func loadDevices(from tabs: TabsStore) -> [SyncedDevice] {
        let registered = SyncAccount.shared.otherDevices()
        let cutoff = Date().addingTimeInterval(-Self.deviceActivityWindow)
        var names = Set<String>()
        return tabs.getAll().compactMap { client -> SyncedDevice? in
            if let registered, !registered.contains(client.clientId), !registered.contains(client.clientName) {
                return nil
            }
            let newest = client.remoteTabs.map(\.lastUsed).max() ?? 0
            let lastActive = Date(timeIntervalSince1970: Double(max(newest, client.lastModified)) / 1000)
            let links: [SyncedLink] = client.remoteTabs.sorted { $0.lastUsed > $1.lastUsed }.compactMap { tab in
                guard let first = tab.urlHistory.first, let url = URL(string: first),
                      url.scheme?.hasPrefix("http") == true else {
                    return nil
                }
                return SyncedLink(title: tab.title, url: url)
            }
            guard lastActive > cutoff, !links.isEmpty else {
                return nil
            }
            return SyncedDevice(name: client.clientName, lastActive: lastActive, tabs: links)
        }
        .sorted { $0.lastActive > $1.lastActive }
        .filter { names.insert($0.name).inserted }
    }

    private func notifyChange() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .syncedContentDidChange, object: nil)
        }
    }

    // MARK: - Import

    /// A consistent copy of both databases, made with SQLite's backup API.
    private func backUpReynardData() throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let backup = directory
            .appendingPathComponent("Backups", isDirectory: true)
            .appendingPathComponent(formatter.string(from: Date()), isDirectory: true)
        try fileManager.createDirectory(at: backup, withIntermediateDirectories: true)

        let appData = applicationSupport.appendingPathComponent("AppData", isDirectory: true)
        for name in ["Bookmarks", "History"] {
            let source = appData.appendingPathComponent(name).appendingPathComponent(name)
            try Self.copyDatabase(from: source, to: backup.appendingPathComponent(name))
        }
        return backup
    }

    private static func copyDatabase(from source: URL, to destination: URL) throws {
        var from: OpaquePointer?
        var to: OpaquePointer?
        defer {
            sqlite3_close(from)
            sqlite3_close(to)
        }
        guard sqlite3_open_v2(source.path, &from, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_open(destination.path, &to) == SQLITE_OK,
              let copy = sqlite3_backup_init(to, "main", from, "main") else {
            throw CocoaError(.fileReadUnknown)
        }
        let step = sqlite3_backup_step(copy, -1)
        sqlite3_backup_finish(copy)
        guard step == SQLITE_DONE else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    private static func rows(in database: URL, _ sql: String) throws -> [[String]] {
        var handle: OpaquePointer?
        var statement: OpaquePointer?
        defer {
            sqlite3_finalize(statement)
            sqlite3_close(handle)
        }
        // Read-write so that SQLite can read a backup left in WAL mode; this is our own copy.
        guard sqlite3_open(database.path, &handle) == SQLITE_OK,
              sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            throw CocoaError(.fileReadCorruptFile)
        }

        var rows: [[String]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append((0..<sqlite3_column_count(statement)).map { column in
                sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
            })
        }
        return rows
    }

    private func importBookmarks(from database: URL) throws -> Int {
        guard let places else {
            return 0
        }

        let rows = try Self.rows(in: database, "SELECT url, title FROM bookmarks WHERE type = 1 ORDER BY date_added;")
        let writer = places.getWriter()
        var folder: String?
        var count = 0
        var uploaded = Set(UserDefaults.standard.stringArray(forKey: Keys.uploadedBookmarks) ?? [])
        defer {
            UserDefaults.standard.set(Array(uploaded), forKey: Keys.uploadedBookmarks)
        }
        for row in rows {
            let url = row[0]
            guard url.hasPrefix("http"), !uploaded.contains(url) else {
                continue
            }
            guard try writer.getBookmarksWithURL(url: url).isEmpty else {
                uploaded.insert(url)
                continue
            }
            if folder == nil {
                folder = try reynardFolder()
            }
            try writer.createBookmark(parentGUID: folder!, url: url, title: row[1])
            uploaded.insert(url)
            count += 1
        }
        return count
    }

    private func reynardFolder() throws -> Guid {
        guard let places else {
            throw CocoaError(.fileNoSuchFile)
        }
        let mobile = try places.openReader().getBookmarksTree(rootGUID: BookmarkRoots.MobileFolderGUID, recursive: false)
        let children = (mobile as? BookmarkFolderData)?.children ?? []
        if let existing = children.compactMap({ $0 as? BookmarkFolderData }).first(where: { $0.title == "Reynard" }) {
            return existing.guid
        }
        return try places.getWriter().createFolder(parentGUID: BookmarkRoots.MobileFolderGUID, title: "Reynard")
    }

    private func importHistory(from database: URL) throws -> Int {
        guard let places else {
            return 0
        }

        let since = UserDefaults.standard.double(forKey: Keys.importedVisitDate)
        let rows = try Self.rows(in: database, """
            SELECT history.url, history.title, visits.date FROM visits
            JOIN history ON history.id = visits.siteID
            WHERE visits.is_redirect_source = 0 AND visits.date > \(since)
            ORDER BY visits.date DESC LIMIT 5000;
            """)
        let writer = places.getWriter()
        var count = 0
        var newest = since
        for row in rows {
            guard row[0].hasPrefix("http"), let date = Double(row[2]) else {
                continue
            }
            try writer.applyObservation(visitObservation: VisitObservation(
                url: row[0],
                title: row[1],
                visitType: .link,
                at: Int64(date * 1000)
            ))
            newest = max(newest, date)
            count += 1
        }
        UserDefaults.standard.set(newest, forKey: Keys.importedVisitDate)
        return count
    }
}
