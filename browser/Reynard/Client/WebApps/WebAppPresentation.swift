//
//  WebAppPresentation.swift
//  Reynard
//

import UIKit

extension BrowserViewController {
    func addWebApp(title: String, url: URL) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let app = WebAppStore.shared.add(name: trimmed.isEmpty ? (url.host ?? "網頁 App") : trimmed, url: url)
        
        let alert = UIAlertController(
            title: "已加入網頁 App",
            message: "建議用捷徑，點主畫面圖示會直接開 Reynard：\n按「加入捷徑」→ 在捷徑 App 貼上連結（已幫你拷貝）→ 在捷徑的分享選單選「加入主畫面」。\n\n描述檔的圖示在部分 iOS 版本會先經過 Safari。\n\n免責說明：這是實驗功能，捷徑與描述檔都要由你自己確認加入。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "加入捷徑", style: .default) { [weak self] _ in
            UIPasteboard.general.string = app.launchURL.absoluteString
            self?.shareWebAppShortcut()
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
