//
//  WebAppListViewController.swift
//  Reynard
//

import UIKit

final class WebAppListViewController: UITableViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "網頁 App"
    }
    
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return WebAppStore.shared.apps.count
    }
    
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let app = WebAppStore.shared.apps[indexPath.row]
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.text = app.name
        cell.detailTextLabel?.text = app.url.absoluteString
        cell.detailTextLabel?.textColor = .secondaryLabel
        return cell
    }
    
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        return "在分享選單選「加到主畫面（網頁 App）」新增。左滑可刪除；主畫面圖示要另外到「設定」移除描述檔。"
    }
    
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        present(WebAppViewController(app: WebAppStore.shared.apps[indexPath.row]), animated: true)
    }
    
    override func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath) {
        guard editingStyle == .delete else {
            return
        }
        WebAppStore.shared.remove(id: WebAppStore.shared.apps[indexPath.row].id)
        tableView.deleteRows(at: [indexPath], with: .automatic)
    }
}
