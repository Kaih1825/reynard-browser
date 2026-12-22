//
//  FirefoxSyncViewController.swift
//  Reynard
//
//  Settings screen for the experimental Firefox Sync support.
//

import LocalAuthentication
import UIKit

final class FirefoxSyncViewController: UITableViewController {
    /// The open, non-private tabs; set by the browser window.
    static var openTabs: () -> [SyncedLink] = { [] }

    private enum Section {
        case account([Action])
        case items
        case passwords
    }

    private enum Action {
        case signIn, sync, signOut

        var title: String {
            switch self {
            case .signIn: return NSLocalizedString("Sign In to Firefox Account", comment: "")
            case .sync: return NSLocalizedString("Sync Now", comment: "")
            case .signOut: return NSLocalizedString("Sign Out", comment: "")
            }
        }
    }

    private static let notice = NSLocalizedString("Synced bookmarks appear in Bookmarks, history is merged into History, and tabs from other devices are under “Synced” in the tab overview.\n\nDisclaimer: after signing in, Reynard uploads this phone’s bookmarks, history and open tabs to your Firefox account. Deleting a bookmark here does not delete the copy in the account. This is an unofficial experimental feature; use it at your own risk.", comment: "")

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
        title = NSLocalizedString("Firefox Sync", comment: "")
        reload()
    }

    private var sections: [Section] {
        let account = Section.account(email == nil ? [.signIn] : [.sync, .signOut])
        return [account, .items] + (email != nil && SyncItem.passwords.isEnabled ? [.passwords] : [])
    }

    @objc private func itemSwitched(_ control: UISwitch) {
        SyncItem.allCases[control.tag].isEnabled = control.isOn
        tableView.reloadData()
    }

    private func showPasswords() {
        let context = LAContext()
        let reason = NSLocalizedString("Unlock your synced passwords", comment: "")
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { [weak self] success, _ in
            guard success else {
                return
            }
            DispatchQueue.main.async {
                self?.navigationController?.pushViewController(SyncedPasswordsViewController(), animated: true)
            }
        }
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
                self?.status = NSLocalizedString("Signed in. Tap “Sync Now”.", comment: "")
                self?.reload()
            }
            navigationController?.pushViewController(signIn, animated: true)
        case .sync:
            start(NSLocalizedString("Syncing…", comment: ""))
            SyncData.shared.sync(localTabs: Self.openTabs()) { [weak self] result in
                switch result {
                case .success(let summary):
                    self?.finish(String(format: NSLocalizedString("Sync finished: %@", comment: ""), summary))
                case .failure(let error):
                    self?.finish(String(format: NSLocalizedString("Sync failed: %@", comment: ""), error.localizedDescription))
                }
            }
        case .signOut:
            start(NSLocalizedString("Signing out…", comment: ""))
            SyncAccount.shared.signOut { [weak self] _ in
                SyncData.shared.erase()
                self?.email = nil
                self?.finish(NSLocalizedString("Signed out and synced data removed. Reynard’s own bookmarks and history are unchanged.", comment: ""))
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
        case .items: return SyncItem.allCases.count
        case .passwords: return 1
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch sections[section] {
        case .account: return email
        case .items: return NSLocalizedString("Items to Sync", comment: "")
        case .passwords: return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch sections[section] {
        case .account: return status
        case .items: return NSLocalizedString("Turning an item off keeps what was already synced. Passwords are downloaded for viewing and copying; they are not filled into pages automatically.", comment: "")
        case .passwords: return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        switch sections[indexPath.section] {
        case .account(let actions):
            cell.textLabel?.text = actions[indexPath.row].title
            cell.textLabel?.textColor = isBusy ? .secondaryLabel : view.tintColor
        case .items:
            let item = SyncItem.allCases[indexPath.row]
            cell.textLabel?.text = item.title
            cell.selectionStyle = .none
            let control = UISwitch()
            control.isOn = item.isEnabled
            control.isEnabled = !isBusy
            control.tag = indexPath.row
            control.addTarget(self, action: #selector(itemSwitched(_:)), for: .valueChanged)
            cell.accessoryView = control
        case .passwords:
            cell.textLabel?.text = NSLocalizedString("Synced Passwords", comment: "")
            cell.accessoryType = .disclosureIndicator
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section] {
        case .account(let actions):
            perform(actions[indexPath.row])
        case .items:
            break
        case .passwords:
            showPasswords()
        }
    }
}
