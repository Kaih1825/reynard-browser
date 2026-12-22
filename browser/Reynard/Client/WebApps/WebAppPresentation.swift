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
            message: "要在主畫面放圖示，有兩種方法：\n1. 產生描述檔 → 儲存到「檔案」→ 點它 → 到「設定」安裝。\n2. 拷貝連結，在「捷徑」App 建一個「打開 URL」捷徑，再加到主畫面。",
            preferredStyle: .alert
        )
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
