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

struct SyncedLink {
    let title: String
    let url: URL
}

struct SyncedDevice {
    let name: String
    let tabs: [SyncedLink]
}

struct SyncedContent {
    var devices: [SyncedDevice] = []
    var bookmarks: [SyncedLink] = []
    var history: [SyncedLink] = []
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
    }

    private static let engines = ["bookmarks", "history", "tabs"]

    private let queue = DispatchQueue(label: "com.minh-ton.Reynard.SyncData")
    private let fileManager = FileManager.default
    private var places: PlacesAPI?
    private var tabs: TabsStore?
    private let manager = SyncManager()

    private var applicationSupport: URL {
        fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    private var directory: URL {
        applicationSupport.appendingPathComponent("FirefoxSync", isDirectory: true)
    }

    private init() {}

    // MARK: - Public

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
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            tabs.setLocalTabs(remoteTabs: localTabs.map {
                RemoteTabRecord(title: $0.title, urlHistory: [$0.url.absoluteString], icon: nil, lastUsed: now)
            })
            places.registerWithSyncManager()
            tabs.registerWithSyncManager()

            let result = try self.manager.sync(params: SyncParams(
                reason: .user,
                engines: .some(engines: Self.engines),
                // Keeps the account's choice of engines for other devices untouched.
                engineChoicesModel: .device,
                enabledEngines: Self.engines,
                localEncryptionKeys: [:],
                authInfo: authorization.info,
                persistedState: UserDefaults.standard.string(forKey: Keys.persistedState),
                deviceSettings: DeviceSettings(
                    fxaDeviceId: authorization.deviceID,
                    name: SyncAccount.shared.deviceName,
                    kind: .mobile
                )
            ))
            UserDefaults.standard.set(result.persistedState, forKey: Keys.persistedState)

            let failures = result.failures.map { "\($0.key): \($0.value)" }.sorted()
            let done = result.successful.sorted().joined(separator: ", ")
            return ([done] + failures).filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }

    /// Copies Reynard's bookmarks and history into the synced copy, from a backup taken first.
    func importReynardData(_ completion: @escaping @MainActor (Result<ImportSummary, Error>) -> Void) {
        run(completion) {
            try self.open()
            let backup = try self.backUpReynardData()
            var summary = ImportSummary()
            summary.backupName = backup.lastPathComponent
            summary.bookmarks = try self.importBookmarks(from: backup.appendingPathComponent("Bookmarks"))
            summary.visits = try self.importHistory(from: backup.appendingPathComponent("History"))
            return summary
        }
    }

    /// Removes the synced copy (not Reynard's data, and not the backups).
    func erase() {
        queue.async {
            self.places = nil
            self.tabs = nil
            for name in ["places.db", "places.db-wal", "places.db-shm", "tabs.db", "tabs.db-wal", "tabs.db-shm"] {
                try? self.fileManager.removeItem(at: self.directory.appendingPathComponent(name))
            }
            UserDefaults.standard.removeObject(forKey: Keys.persistedState)
            UserDefaults.standard.removeObject(forKey: Keys.importedVisitDate)
        }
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

        content.devices = tabs.getAll().map { client in
            SyncedDevice(name: client.clientName, tabs: client.remoteTabs.compactMap { tab in
                guard let first = tab.urlHistory.first, let url = URL(string: first) else {
                    return nil
                }
                return SyncedLink(title: tab.title, url: url)
            })
        }
        let reader = try places.openReader()
        content.bookmarks = try reader.getRecentBookmarks(limit: 200).compactMap { item in
            URL(string: item.url).map { SyncedLink(title: item.title, url: $0) }
        }
        let page = try reader.getVisitPageWithBound(
            bound: Int64(Date().timeIntervalSince1970 * 1000),
            offset: 0,
            count: 100,
            excludedTypes: VisitTransitionSet(0)
        )
        content.history = page.infos.compactMap { visit in
            URL(string: visit.url).map { SyncedLink(title: visit.title ?? visit.url, url: $0) }
        }
        return content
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
        for row in rows {
            let url = row[0]
            guard url.hasPrefix("http"), try writer.getBookmarksWithURL(url: url).isEmpty else {
                continue
            }
            if folder == nil {
                folder = try writer.createFolder(parentGUID: BookmarkRoots.MobileFolderGUID, title: "Reynard")
            }
            try writer.createBookmark(parentGUID: folder!, url: url, title: row[1])
            count += 1
        }
        return count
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
