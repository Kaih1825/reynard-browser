//
//  FirefoxSyncViewController.swift
//  Reynard
//
//  Settings screen for the experimental Firefox Sync support.
//

import UIKit

final class FirefoxSyncViewController: UITableViewController {
    /// The open, non-private tabs; set by the browser window.
    static var openTabs: () -> [SyncedLink] = { [] }

    private enum Section {
        case account([Action])
        case links(title: String, items: [SyncedLink])
    }

    private enum Action {
        case signIn, sync, importData, signOut

        var title: String {
            switch self {
            case .signIn: return "登入 Firefox 帳號"
            case .sync: return "立即同步"
            case .importData: return "把 Reynard 的書籤和紀錄加入同步"
            case .signOut: return "登出"
            }
        }
    }

    private var email: String?
    private var content = SyncedContent()
    private var status = "實驗功能：還沒有用真正的帳號測試過。請先用測試帳號。"
    private var isBusy = false

    init() {
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Firefox 同步"
        reload()
    }

    private var sections: [Section] {
        var sections: [Section] = [.account(email == nil ? [.signIn, .importData] : [.sync, .importData, .signOut])]
        for device in content.devices where !device.tabs.isEmpty {
            sections.append(.links(title: "\(device.name) 的分頁", items: device.tabs))
        }
        if !content.bookmarks.isEmpty {
            sections.append(.links(title: "同步資料裡的書籤", items: content.bookmarks))
        }
        if !content.history.isEmpty {
            sections.append(.links(title: "同步資料裡的瀏覽紀錄", items: content.history))
        }
        return sections
    }

    private func reload() {
        SyncAccount.shared.loadStatus { [weak self] result in
            switch result {
            case .success(let email):
                self?.email = email
            case .failure(let error):
                self?.status = error.localizedDescription
            }
            self?.tableView.reloadData()
        }
        SyncData.shared.content { [weak self] result in
            switch result {
            case .success(let content):
                self?.content = content
            case .failure(let error):
                self?.status = error.localizedDescription
            }
            self?.tableView.reloadData()
        }
    }

    // MARK: - Actions

    private func perform(_ action: Action) {
        guard !isBusy else {
            return
        }

        switch action {
        case .signIn:
            let signIn = FirefoxSignInViewController { [weak self] in
                self?.status = "已登入。按「立即同步」。"
                self?.reload()
            }
            navigationController?.pushViewController(signIn, animated: true)
        case .sync:
            start("同步中…")
            SyncData.shared.sync(localTabs: Self.openTabs()) { [weak self] result in
                switch result {
                case .success(let summary):
                    self?.finish("同步完成：\(summary)")
                case .failure(let error):
                    self?.finish("同步失敗：\(error.localizedDescription)")
                }
            }
        case .importData:
            start("先備份，再複製…")
            SyncData.shared.importReynardData { [weak self] result in
                switch result {
                case .success(let summary):
                    self?.finish("已複製 \(summary.bookmarks) 個書籤、\(summary.visits) 筆紀錄。備份：\(summary.backupName)")
                case .failure(let error):
                    self?.finish("匯入失敗：\(error.localizedDescription)")
                }
            }
        case .signOut:
            start("登出中…")
            SyncAccount.shared.signOut { [weak self] _ in
                SyncData.shared.erase()
                self?.email = nil
                self?.finish("已登出，同步資料已清除。Reynard 原本的書籤和紀錄沒有變動。")
            }
        }
    }

    private func start(_ message: String) {
        isBusy = true
        status = message
        tableView.reloadData()
    }

    private func finish(_ message: String) {
        isBusy = false
        status = message
        reload()
    }

    private func open(_ url: URL) {
        // Through the app's own URL scheme, which opens a new tab.
        var components = URLComponents()
        components.scheme = "reynard"
        components.host = "open"
        let allowed = CharacterSet.alphanumerics
        components.percentEncodedQuery = "url=" + (url.absoluteString.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        guard let link = components.url else {
            return
        }
        view.window?.rootViewController?.dismiss(animated: true)
        UIApplication.shared.open(link)
    }

    // MARK: - Table

    override func numberOfSections(in tableView: UITableView) -> Int {
        sections.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch sections[section] {
        case .account(let actions): return actions.count
        case .links(_, let items): return items.count
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch sections[section] {
        case .account: return email
        case .links(let title, _): return title
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard case .account = sections[section] else {
            return nil
        }
        return status
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        switch sections[indexPath.section] {
        case .account(let actions):
            cell.textLabel?.text = actions[indexPath.row].title
            cell.textLabel?.textColor = isBusy ? .secondaryLabel : view.tintColor
        case .links(_, let items):
            let item = items[indexPath.row]
            cell.textLabel?.text = item.title.isEmpty ? item.url.absoluteString : item.title
            cell.detailTextLabel?.text = item.url.absoluteString
            cell.detailTextLabel?.textColor = .secondaryLabel
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section] {
        case .account(let actions):
            perform(actions[indexPath.row])
        case .links(_, let items):
            open(items[indexPath.row].url)
        }
    }
}
