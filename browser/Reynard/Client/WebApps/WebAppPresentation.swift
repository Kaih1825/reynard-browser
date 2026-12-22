//
//  WebAppPresentation.swift
//  Reynard
//

import UIKit

extension BrowserViewController {
    func addWebApp(title: String, url: URL) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let app = WebAppStore.shared.add(name: trimmed.isEmpty ? (url.host ?? NSLocalizedString("Web App", comment: "")) : trimmed, url: url)
        presentWebAppOptions(app)
    }
    
    private func presentWebAppOptions(_ app: WebApp) {
        let alert = UIAlertController(
            title: NSLocalizedString("Web App Added", comment: ""),
            message: NSLocalizedString("A shortcut works best: tapping its Home Screen icon opens Reynard directly.\nTap “Add Shortcut”, paste the link (already copied) in Shortcuts, then choose “Add to Home Screen” from the shortcut’s share menu.\nTo use the site’s icon, first tap “Save Site Icon” to put it in Files, then tap the icon while adding and choose “Choose File”.\n\nOn some iOS versions a profile icon opens Safari first.\n\nDisclaimer: this is experimental. You confirm adding the shortcut or profile yourself.", comment: ""),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: NSLocalizedString("Add Shortcut", comment: ""), style: .default) { [weak self] _ in
            UIPasteboard.general.string = app.launchURL.absoluteString
            self?.shareWebAppShortcut()
        })
        alert.addAction(UIAlertAction(title: NSLocalizedString("Save Site Icon", comment: ""), style: .default) { [weak self] _ in
            self?.shareWebAppIcon(app)
        })
        alert.addAction(UIAlertAction(title: NSLocalizedString("Create Profile", comment: ""), style: .default) { [weak self] _ in
            self?.shareWebAppProfile(app)
        })
        alert.addAction(UIAlertAction(title: NSLocalizedString("Copy Link", comment: ""), style: .default) { _ in
            UIPasteboard.general.string = app.launchURL.absoluteString
        })
        alert.addAction(UIAlertAction(title: NSLocalizedString("Open Now", comment: ""), style: .default) { [weak self] _ in
            self?.openWebApp(id: app.id)
        })
        alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .cancel))
        present(alert, animated: true)
    }
    
    func openWebApp(id: String) {
        guard let app = WebAppStore.shared.app(id: id) else {
            return
        }
        
        var top: UIViewController = view.window?.rootViewController ?? self
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            if (presented as? WebAppViewController)?.appID == id {
                return
            }
            top = presented
        }
        top.present(WebAppViewController(app: app), animated: true)
    }
    
    // iOS does not let an app create shortcuts, so hand the bundled one to the
    // Shortcuts app; it asks for the copied link while being added.
    private func shareWebAppShortcut() {
        guard let file = Bundle.main.url(forResource: "ReynardWebApp", withExtension: "shortcut") else {
            return
        }
        let sourceView = browserChrome.sharePopoverSourceView()
        presentShareSheet(items: [file], sourceView: sourceView, sourceRect: sourceView.bounds)
    }
    
    // Shortcuts cannot take an icon from the app, so save it for the user to pick.
    private func shareWebAppIcon(_ app: WebApp) {
        Task { @MainActor in
            guard let data = await FaviconStore.shared.favicon(for: app.url)?.pngData() else {
                let alert = UIAlertController(title: NSLocalizedString("No Site Icon Found", comment: ""), message: nil, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .cancel) { [weak self] _ in
                    self?.presentWebAppOptions(app)
                })
                present(alert, animated: true)
                return
            }
            
            let name = app.name.components(separatedBy: CharacterSet(charactersIn: "/:")).joined(separator: " ")
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).png")
            guard (try? data.write(to: file)) != nil else {
                return
            }
            
            let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            // Saving to Photos needs a permission the app does not declare.
            share.excludedActivityTypes = [.saveToCameraRoll]
            share.completionWithItemsHandler = { [weak self] _, _, _, _ in
                self?.presentWebAppOptions(app)
            }
            let sourceView = browserChrome.sharePopoverSourceView()
            share.popoverPresentationController?.sourceView = sourceView
            share.popoverPresentationController?.sourceRect = sourceView.bounds
            present(share, animated: true)
        }
    }
    
    private func shareWebAppProfile(_ app: WebApp) {
        Task { @MainActor in
            let icon = await FaviconStore.shared.favicon(for: app.url)
            guard let file = try? WebAppProfile.write(for: app, icon: icon) else {
                return
            }
            
            let sourceView = browserChrome.sharePopoverSourceView()
            presentShareSheet(items: [file], sourceView: sourceView, sourceRect: sourceView.bounds)
        }
    }
}
