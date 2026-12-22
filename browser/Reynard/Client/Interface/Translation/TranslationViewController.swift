//
//  TranslationViewController.swift
//  Reynard
//
//  Translate the current page (when opened from its menu), pick the language to
//  translate into, and manage the downloaded language models.
//

import GeckoView
import UIKit

final class TranslationViewController: UITableViewController {
    private enum Section {
        case page, language, models
    }
    
    private static let targetKey = "Translation.TargetLanguage"
    
    private let session: GeckoSession?
    private var sources: [TranslationLanguage] = []
    private var targets: [TranslationLanguage] = []
    private var models: [TranslationModel] = []
    private var chosenSource: String?
    private var busy: String?
    private var status: String?
    
    private var target: String {
        get { UserDefaults.standard.string(forKey: Self.targetKey) ?? "zh-Hant" }
        set { UserDefaults.standard.set(newValue, forKey: Self.targetKey) }
    }
    
    /// The language of the page as detected, unless the reader picked another.
    private var source: String? {
        return chosenSource ?? session?.translationState.pageLanguage
    }
    
    private var sections: [Section] {
        return session == nil ? [.language, .models] : [.page, .language, .models]
    }
    
    init(session: GeckoSession?) {
        self.session = session
        super.init(style: .insetGrouped)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        title = session == nil ? "翻譯" : "翻譯網頁"
        if session != nil {
            navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(close))
        }
        status = "讀取語言清單…"
        Task { @MainActor in
            do {
                (sources, targets) = try await TranslationsController.languages()
                status = nil
                tableView.reloadData()
                models = try await TranslationsController.models()
            } catch {
                status = "無法讀取語言清單：\(error.localizedDescription)"
            }
            tableView.reloadData()
        }
    }
    
    @objc private func close() {
        dismiss(animated: true)
    }
    
    private func name(of code: String) -> String {
        return (targets + sources).first { $0.code == code }?.name ?? code
    }
    
    private func sizeText(_ bytes: Int64) -> String {
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
    
    private var sortedModels: [TranslationModel] {
        return models.sorted { ($0.isDownloaded ? 0 : 1, $0.name) < ($1.isDownloaded ? 0 : 1, $1.name) }
    }
    
    // MARK: - Actions
    
    private func pickLanguage(_ languages: [TranslationLanguage], selected: String?, then: @escaping (String) -> Void) {
        let picker = TranslationLanguagePicker(languages: languages, selected: selected) { [weak self] code in
            then(code)
            self?.status = nil
            self?.tableView.reloadData()
        }
        navigationController?.pushViewController(picker, animated: true)
    }
    
    private func translate() {
        guard let session, busy == nil else {
            return
        }
        guard let source else {
            pickLanguage(sources, selected: nil) { [weak self] in self?.chosenSource = $0 }
            return
        }
        guard source != target else {
            status = "原文和目標語言相同。"
            tableView.reloadData()
            return
        }
        Task { @MainActor in
            let size = (try? await TranslationsController.downloadSize(from: source, to: target)) ?? 0
            guard size > 0 else {
                return run(session, from: source)
            }
            confirm("要下載 \(sizeText(size)) 的語言模型嗎？", action: "下載並翻譯") { [weak self] in
                self?.run(session, from: source)
            }
        }
    }
    
    private func run(_ session: GeckoSession, from source: String) {
        busy = "page"
        status = "翻譯中…第一次使用需要等模型下載。"
        tableView.reloadData()
        Task { @MainActor in
            do {
                try await session.translate(from: source, to: target)
                dismiss(animated: true)
            } catch {
                status = "翻譯失敗：\(error.localizedDescription)"
            }
            busy = nil
            tableView.reloadData()
        }
    }
    
    private func restore() {
        Task { @MainActor in
            try? await session?.restoreOriginalLanguage()
            dismiss(animated: true)
        }
    }
    
    private func toggle(_ model: TranslationModel) {
        guard busy == nil else {
            return
        }
        let title = model.isDownloaded
            ? "要刪除「\(model.name)」的語言模型嗎？"
            : "要下載「\(model.name)」的語言模型嗎？（\(sizeText(model.size))）"
        confirm(title, action: model.isDownloaded ? "刪除" : "下載") { [weak self] in
            guard let self else { return }
            busy = model.code
            tableView.reloadData()
            Task { @MainActor in
                do {
                    if model.isDownloaded {
                        try await TranslationsController.delete(language: model.code)
                    } else {
                        try await TranslationsController.download(language: model.code)
                    }
                    self.models = try await TranslationsController.models()
                    self.status = nil
                } catch {
                    self.status = "操作失敗：\(error.localizedDescription)"
                }
                self.busy = nil
                self.tableView.reloadData()
            }
        }
    }
    
    private func confirm(_ title: String, action: String, then: @escaping () -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: action, style: .default) { _ in then() })
        present(alert, animated: true)
    }
    
    // MARK: - Table
    
    override func numberOfSections(in tableView: UITableView) -> Int {
        return sections.count
    }
    
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch sections[section] {
        case .page: return session?.translationState.translatedTo == nil ? 2 : 3
        case .language: return 1
        case .models: return models.count
        }
    }
    
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch sections[section] {
        case .page: return "這個網頁"
        case .language: return nil
        case .models: return "語言模型"
        }
    }
    
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch sections[section] {
        case .page: return status
        case .language: return session == nil ? status : nil
        case .models: return "翻譯在手機上執行，網頁內容不會送出去。語言模型從 Mozilla 下載；非英文之間的翻譯會經過英文，需要兩邊的模型。"
        }
    }
    
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        switch sections[indexPath.section] {
        case .page:
            if indexPath.row == 0 {
                cell.textLabel?.text = "原文"
                cell.detailTextLabel?.text = source.map { name(of: $0) } ?? "請選擇"
                cell.accessoryType = .disclosureIndicator
            } else {
                cell.textLabel?.text = indexPath.row == 1 ? "翻譯" : "顯示原文"
                cell.textLabel?.textColor = busy == nil ? view.tintColor : .secondaryLabel
            }
        case .language:
            cell.textLabel?.text = "翻譯成"
            cell.detailTextLabel?.text = name(of: target)
            cell.accessoryType = .disclosureIndicator
        case .models:
            let model = sortedModels[indexPath.row]
            cell.textLabel?.text = model.name
            if busy == model.code {
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.startAnimating()
                cell.accessoryView = spinner
            } else {
                cell.detailTextLabel?.text = model.isDownloaded ? "已下載" : sizeText(model.size)
            }
        }
        return cell
    }
    
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section] {
        case .page:
            switch indexPath.row {
            case 0: pickLanguage(sources, selected: source) { [weak self] in self?.chosenSource = $0 }
            case 1: translate()
            default: restore()
            }
        case .language:
            pickLanguage(targets, selected: target) { [weak self] in self?.target = $0 }
        case .models:
            toggle(sortedModels[indexPath.row])
        }
    }
}

private final class TranslationLanguagePicker: UITableViewController {
    private let languages: [TranslationLanguage]
    private let selected: String?
    private let onPick: (String) -> Void
    
    init(languages: [TranslationLanguage], selected: String?, onPick: @escaping (String) -> Void) {
        self.languages = languages
        self.selected = selected
        self.onPick = onPick
        super.init(style: .insetGrouped)
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "選擇語言"
    }
    
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return languages.count
    }
    
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.text = languages[indexPath.row].name
        cell.accessoryType = languages[indexPath.row].code == selected ? .checkmark : .none
        return cell
    }
    
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        onPick(languages[indexPath.row].code)
        navigationController?.popViewController(animated: true)
    }
}
