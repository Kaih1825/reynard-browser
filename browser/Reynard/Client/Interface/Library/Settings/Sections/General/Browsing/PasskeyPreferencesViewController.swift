//
//  PasskeyPreferencesViewController.swift
//  Reynard
//

import UIKit

final class PasskeyPreferencesViewController: SettingsTableViewController {
    init() {
        super.init(style: .insetGrouped)
        title = NSLocalizedString("Passkey", comment: "")
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func numberOfSections(in tableView: UITableView) -> Int {
        return 1
    }
    
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return PasskeyMode.allCases.count
    }
    
    override func sectionText(for section: Int) -> SettingsSectionText {
        return SettingsSectionText(footerTitle: NSLocalizedString("Tells websites whether this phone can use passkeys. Automatic says yes only while a known password manager extension is enabled; for other extensions choose “Always supported”. Reload the page after changing this.", comment: ""))
    }
    
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let mode = PasskeyMode.allCases[indexPath.row]
        let cell = SettingsTableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.text = mode.title
        cell.accessoryType = Prefs.BrowsingSettings.passkeyMode == mode ? .checkmark : .none
        return cell
    }
    
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        Prefs.BrowsingSettings.passkeyMode = PasskeyMode.allCases[indexPath.row]
        PasskeyPolicyController.apply()
        tableView.reloadData()
    }
}
