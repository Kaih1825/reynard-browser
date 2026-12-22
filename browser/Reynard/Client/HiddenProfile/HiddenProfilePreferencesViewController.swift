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
        title = "隱藏 Profile"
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
            return "不把隱藏 Profile 播放的內容顯示在控制中心和鎖定畫面。"
        case .rebuild:
            return nil
        }
    }
    
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        switch sections[indexPath.section][indexPath.row] {
        case .enabled:
            configure(cell, title: "啟用", isOn: HiddenProfile.isEnabled, action: #selector(enabledChanged(_:)))
        case .hidesMedia:
            configure(cell, title: "隱藏媒體資訊", isOn: HiddenProfile.hidesMedia, action: #selector(hidesMediaChanged(_:)))
        case .rebuild:
            cell.textLabel?.text = "重建隱藏 Profile…"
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
            title: "重建隱藏 Profile？",
            message: "它的分頁、紀錄、書籤、網站登入和快取會永久刪除，無法復原。一般資料和附加元件不受影響。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "刪除並重建", style: .destructive) { _ in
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
            let alert = UIAlertController(title: "需要 Face ID", message: "請先在 iPhone 設定中啟用 Face ID。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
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
            title: "已啟用",
            message: "在私密瀏覽畫面的狐狸上連點 10 下，通過 Face ID 後進入。\n\n在裡面連點分頁按鈕 3 下，或離開 App，就回到一般畫面。\n\n分頁、紀錄、書籤和網站登入分開；附加元件共用。這段說明只在開啟時顯示。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "知道了", style: .default))
        present(alert, animated: true)
    }
    
    @objc private func hidesMediaChanged(_ toggle: UISwitch) {
        HiddenProfile.hidesMedia = toggle.isOn
    }
}
