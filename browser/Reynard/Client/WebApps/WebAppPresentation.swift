//
//  WebAppPresentation.swift
//  Reynard
//

import UIKit

extension BrowserViewController {
    func addWebApp(title: String, url: URL) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let app = WebAppStore.shared.add(name: trimmed.isEmpty ? (url.host ?? "網頁 App") : trimmed, url: url)
        presentWebAppOptions(app)
    }
    
    private func presentWebAppOptions(_ app: WebApp) {
        let alert = UIAlertController(
            title: "已加入網頁 App",
            message: "建議用捷徑，點主畫面圖示會直接開 Reynard：\n按「加入捷徑」→ 在捷徑 App 貼上連結（已幫你拷貝）→ 在捷徑的分享選單選「加入主畫面」。\n想用網站圖示：先按「儲存網站圖示」存到「檔案」，加入主畫面時點圖示 →「選擇檔案」。\n\n描述檔的圖示在部分 iOS 版本會先經過 Safari。\n\n免責說明：這是實驗功能，捷徑與描述檔都要由你自己確認加入。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "加入捷徑", style: .default) { [weak self] _ in
            UIPasteboard.general.string = app.launchURL.absoluteString
            self?.shareWebAppShortcut()
        })
        alert.addAction(UIAlertAction(title: "儲存網站圖示", style: .default) { [weak self] _ in
            self?.shareWebAppIcon(app)
        })
        alert.addAction(UIAlertAction(title: "產生描述檔", style: .default) { [weak self] _ in
            self?.shareWebAppProfile(app)
        })
        alert.addAction(UIAlertAction(title: "拷貝連結", style: .default) { _ in
            UIPasteboard.general.string = app.launchURL.absoluteString
        })
        alert.addAction(UIAlertAction(title: "現在打開", style: .default) { [weak self] _ in
            self?.openWebApp(id: app.id)
        })
        alert.addAction(UIAlertAction(title: "好", style: .cancel))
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
                let alert = UIAlertController(title: "找不到網站圖示", message: nil, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "好", style: .cancel) { [weak self] _ in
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
