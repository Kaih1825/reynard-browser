//
//  SyncedViews.swift
//  Reynard
//
//  Synced bookmarks and tabs, shown inside the library and the tab overview.
//

import UIKit

@MainActor
enum SyncedLinkCell {
    static func make(_ link: SyncedLink) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.text = link.title.isEmpty ? link.url.absoluteString : link.title
        cell.detailTextLabel?.text = link.url.host ?? link.url.absoluteString
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.imageView?.tintColor = .secondaryLabel
        if let favicon = FaviconStore.shared.cachedFavicon(for: link.url) {
            cell.imageView?.image = sized(favicon)
            return cell
        }
        cell.imageView?.image = sized(UIImage(systemName: "globe")?.withTintColor(.secondaryLabel))
        Task { @MainActor [weak cell] in
            guard let favicon = await FaviconStore.shared.favicon(for: link.url) else {
                return
            }
            cell?.imageView?.image = sized(favicon)
            cell?.setNeedsLayout()
        }
        return cell
    }

    /// Favicons come in many sizes; rows need them all the same.
    private static func sized(_ image: UIImage?) -> UIImage? {
        guard let image else {
            return nil
        }
        let size = CGSize(width: 24, height: 24)
        return UIGraphicsImageRenderer(size: size).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    static func folder(title: String) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.text = title
        cell.imageView?.image = UIImage(systemName: "folder")
        cell.accessoryType = .disclosureIndicator
        return cell
    }
}

final class SyncedBookmarksViewController: UITableViewController {
    private let nodes: [SyncedBookmarkNode]

    init(title: String, nodes: [SyncedBookmarkNode]) {
        self.nodes = nodes
        super.init(style: .insetGrouped)
        self.title = title
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        nodes.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch nodes[indexPath.row] {
        case .folder(let title, _): return SyncedLinkCell.folder(title: title)
        case .link(let link): return SyncedLinkCell.make(link)
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch nodes[indexPath.row] {
        case .folder(let title, let children):
            navigationController?.pushViewController(SyncedBookmarksViewController(title: title, nodes: children), animated: true)
        case .link(let link):
            guard let browser = LibrarySharedUtils.resolvedBrowserViewController(from: self) else {
                return
            }
            browser.loadViewIfNeeded()
            browser.exitFullscreenIfNeeded()
            browser.tabManager.browse(to: link.url.absoluteString)
            if navigationController?.presentingViewController is BrowserViewController {
                navigationController?.dismiss(animated: true)
            }
        }
    }
}

/// The "synced" page of the tab overview: other devices' tabs, grouped by device.
final class SyncedTabsView: UIView, UITableViewDataSource, UITableViewDelegate {
    var onOpen: ((URL) -> Void)?

    private var devices: [SyncedDevice] = []
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let emptyLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemGray6
        tableView.backgroundColor = .clear
        tableView.dataSource = self
        tableView.delegate = self
        tableView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tableView.frame = bounds
        addSubview(tableView)
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        tableView.backgroundView = emptyLabel
        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(syncNow), for: .valueChanged)
        tableView.refreshControl = refresh
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .syncedContentDidChange, object: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Fetches the other devices' latest tabs, on pull down and when the page is shown.
    @objc func syncNow() {
        SyncData.shared.sync(localTabs: FirefoxSyncViewController.openTabs()) { [weak self] _ in
            self?.tableView.refreshControl?.endRefreshing()
        }
    }

    @objc func reload() {
        emptyLabel.text = devices.isEmpty ? NSLocalizedString("Loading…", comment: "") : nil
        SyncData.shared.content { [weak self] result in
            guard let self else {
                return
            }
            self.devices = (try? result.get().devices) ?? []
            self.emptyLabel.text = self.devices.isEmpty ? NSLocalizedString("No tabs from other devices in the last 30 days", comment: "") : nil
            self.tableView.reloadData()
        }
    }

    func numberOfSections(in tableView: UITableView) -> Int {
        devices.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        devices[section].tabs.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        let formatter = RelativeDateTimeFormatter()
        let device = devices[section]
        return "\(device.name) · \(formatter.localizedString(for: device.lastActive, relativeTo: Date()))"
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        SyncedLinkCell.make(devices[indexPath.section].tabs[indexPath.row])
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        onOpen?(devices[indexPath.section].tabs[indexPath.row].url)
    }
}
