//
//  WebApp.swift
//  Reynard
//
//  "Web apps": a saved site that opens full screen, with its own Home Screen
//  icon. The idea follows 1992Ade/firegecko (MPL-2.0 sources); this code is
//  written independently. FireGecko installs the icon with a TrollStore-only
//  entitlement, so here the user installs a configuration profile instead.
//

import UIKit

struct WebApp: Codable {
    let id: String
    var name: String
    var url: URL
    
    /// What the Home Screen icon opens. Only saved ids are honoured, so a web
    /// page cannot use it to show an arbitrary site without the address bar.
    var launchURL: URL {
        URL(string: "reynard://webapp?id=\(id)")!
    }
}

@MainActor
final class WebAppStore {
    static let shared = WebAppStore()
    
    private(set) var apps: [WebApp] = []
    
    private let fileURL: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support.appendingPathComponent("WebApps.json")
    }()
    
    private init() {
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([WebApp].self, from: data) {
            apps = saved
        }
    }
    
    func app(id: String) -> WebApp? {
        apps.first { $0.id == id }
    }
    
    func add(name: String, url: URL) -> WebApp {
        if let existing = apps.first(where: { $0.url == url }) {
            return existing
        }
        
        let id = UUID().uuidString.lowercased()
        let app = WebApp(id: id, name: name, url: url)
        apps.append(app)
        save()
        return app
    }
    
    func remove(id: String) {
        apps.removeAll { $0.id == id }
        save()
    }
    
    private func save() {
        try? JSONEncoder().encode(apps).write(to: fileURL, options: .atomic)
    }
}
