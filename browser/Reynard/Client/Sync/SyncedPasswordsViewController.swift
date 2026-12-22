//
//  SyncedPasswordsViewController.swift
//  Reynard
//
//  The passwords downloaded from the Firefox account. Opened only after device
//  authentication; this screen never changes them.
//

import UIKit
import UniformTypeIdentifiers

struct SyncedPassword {
    let site: String
    let username: String
    let password: String
}

final class SyncedPasswordsViewController: UITableViewController {
    private var passwords: [SyncedPassword] = []
    private var isLoaded = false

    init() {
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = NSLocalizedString("Synced Passwords", comment: "")
        SyncData.shared.passwords { [weak self] result in
            self?.passwords = (try? result.get()) ?? []
            self?.isLoaded = true
            self?.tableView.reloadData()
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(leave),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
    }

    /// Coming back to the app must not show the list without authenticating again.
    @objc private func leave() {
        navigationController?.popViewController(animated: false)
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        passwords.count
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        isLoaded && passwords.isEmpty ? NSLocalizedString("No synced passwords yet. Tap “Sync Now” first.", comment: "") : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.text = passwords[indexPath.row].site
        cell.detailTextLabel?.text = passwords[indexPath.row].username
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let item = passwords[indexPath.row]
        let sheet = UIAlertController(title: item.site, message: item.username, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: NSLocalizedString("Copy Username", comment: ""), style: .default) { _ in
            Self.copy(item.username)
        })
        sheet.addAction(UIAlertAction(title: NSLocalizedString("Copy Password", comment: ""), style: .default) { _ in
            Self.copy(item.password)
        })
        sheet.addAction(UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel))
        sheet.popoverPresentationController?.sourceView = tableView.cellForRow(at: indexPath)
        present(sheet, animated: true)
    }

    /// Stays on this phone and is cleared after a minute.
    private static func copy(_ text: String) {
        if #available(iOS 14.0, *) {
            UIPasteboard.general.setItems(
                [[UTType.plainText.identifier: text]],
                options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)]
            )
        } else {
            UIPasteboard.general.string = text
        }
    }
}
