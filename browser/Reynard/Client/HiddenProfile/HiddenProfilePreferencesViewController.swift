//
//  HiddenProfilePreferencesViewController.swift
//  Reynard
//

import UIKit

final class HiddenProfilePreferencesViewController: UITableViewController {
    private enum Row {
        case enabled
        case hidesMedia
        case rebuild
    }
    
    private var sections: [[Row]] {
        return HiddenProfile.isEnabled ? [[.enabled], [.hidesMedia], [.rebuild]] : [[.enabled]]
    }
    
    init() {
        super.init(style: .insetGrouped)
        title = NSLocalizedString("Hidden Profile", comment: "")
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func numberOfSections(in tableView: UITableView) -> Int {
        return sections.count
    }
    
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return sections[section].count
    }
    
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch sections[section][0] {
        case .enabled:
            return nil
        case .hidesMedia:
            return NSLocalizedString("Keeps what the hidden profile plays out of Control Center and the Lock Screen.", comment: "")
        case .rebuild:
            return nil
        }
    }
    
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        switch sections[indexPath.section][indexPath.row] {
        case .enabled:
            configure(cell, title: NSLocalizedString("Enable", comment: ""), isOn: HiddenProfile.isEnabled, action: #selector(enabledChanged(_:)))
        case .hidesMedia:
            configure(cell, title: NSLocalizedString("Hide Media Info", comment: ""), isOn: HiddenProfile.hidesMedia, action: #selector(hidesMediaChanged(_:)))
        case .rebuild:
            cell.textLabel?.text = NSLocalizedString("Rebuild Hidden Profile…", comment: "")
            cell.textLabel?.textColor = HiddenProfile.isActive ? .secondaryLabel : .systemRed
        }
        return cell
    }
    
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard sections[indexPath.section][indexPath.row] == .rebuild, !HiddenProfile.isActive else {
            return
        }
        
        let alert = UIAlertController(
            title: NSLocalizedString("Rebuild hidden profile?", comment: ""),
            message: NSLocalizedString("Its tabs, history, bookmarks, downloaded files, website sign-ins and cache are permanently deleted. This cannot be undone. Your regular data and add-ons are not affected.", comment: ""),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel))
        alert.addAction(UIAlertAction(title: NSLocalizedString("Delete and Rebuild", comment: ""), style: .destructive) { _ in
            HiddenProfile.rebuild()
        })
        present(alert, animated: true)
    }
    
    private func configure(_ cell: UITableViewCell, title: String, isOn: Bool, action: Selector) {
        cell.textLabel?.text = title
        cell.selectionStyle = .none
        let toggle = UISwitch()
        toggle.isOn = isOn
        toggle.addTarget(self, action: action, for: .valueChanged)
        cell.accessoryView = toggle
    }
    
    @objc private func enabledChanged(_ toggle: UISwitch) {
        if toggle.isOn, !HiddenProfile.canUseFaceID {
            toggle.setOn(false, animated: true)
            let alert = UIAlertController(title: NSLocalizedString("Face ID Required", comment: ""), message: NSLocalizedString("Turn on Face ID in iPhone Settings first.", comment: ""), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default))
            present(alert, animated: true)
            return
        }
        
        HiddenProfile.isEnabled = toggle.isOn
        tableView.reloadData()
        guard toggle.isOn else {
            return
        }
        
        // Said once, here: left on the page it would tell anyone how to get in.
        let alert = UIAlertController(
            title: NSLocalizedString("Enabled", comment: ""),
            message: NSLocalizedString("Tap the fox on the Private Browsing screen 10 times and pass Face ID to enter.\n\nInside, tap the tabs button 3 times, or leave the app, to return.\n\nTabs, history, bookmarks and website sign-ins are separate; add-ons are shared.", comment: ""),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: NSLocalizedString("Got It", comment: ""), style: .default))
        present(alert, animated: true)
    }
    
    @objc private func hidesMediaChanged(_ toggle: UISwitch) {
        HiddenProfile.hidesMedia = toggle.isOn
    }
}
