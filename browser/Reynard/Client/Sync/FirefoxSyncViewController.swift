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
    }

    private enum Action {
        case signIn, sync, signOut

        var title: String {
            switch self {
            case .signIn: return "登入 Firefox 帳號"
            case .sync: return "立即同步"
            case .signOut: return "登出"
            }
        }
    }

    private static let notice = """
    同步的書籤在「書籤」裡，紀錄併在「瀏覽紀錄」裡，其他裝置的分頁在分頁總覽的「同步」。

    免責說明：登入後，Reynard 會自動把這支手機的書籤、瀏覽紀錄和開著的分頁上傳到你的 Firefox 帳號。在手機刪除書籤不會刪掉帳號裡的那一份。這是非 Mozilla 官方的實驗功能，請自行承擔使用風險。
    """

    private var email: String?
    private var status = FirefoxSyncViewController.notice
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
        [.account(email == nil ? [.signIn] : [.sync, .signOut])]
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

    // MARK: - Table

    override func numberOfSections(in tableView: UITableView) -> Int {
        sections.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch sections[section] {
        case .account(let actions): return actions.count
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        email
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        status
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        switch sections[indexPath.section] {
        case .account(let actions):
            cell.textLabel?.text = actions[indexPath.row].title
            cell.textLabel?.textColor = isBusy ? .secondaryLabel : view.tintColor
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section] {
        case .account(let actions):
            perform(actions[indexPath.row])
        }
    }
}
