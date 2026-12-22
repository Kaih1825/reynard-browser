//
//  PasskeyPreferencesViewController.swift
//  Reynard
//

import UIKit

final class PasskeyPreferencesViewController: SettingsTableViewController {
    init() {
        super.init(style: .insetGrouped)
        title = "Passkey"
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
        return SettingsSectionText(footerTitle: "告訴網站這支手機能不能用 passkey。自動模式只在啟用已知的密碼管理擴充功能時回答支援；清單外的擴充功能請選「一律支援」。更改後請重新整理網頁。")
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
