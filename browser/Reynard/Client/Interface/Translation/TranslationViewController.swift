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
        case page, models
    }
    
    private enum Row {
        case source, target, translate, restore
    }
    
    private static func localizedName(_ code: String, _ fallback: String?) -> String {
        let locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        return locale.localizedString(forIdentifier: code) ?? fallback ?? code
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
    
    /// The page sheet only translates; models are managed from Settings.
    private var sections: [Section] {
        return session == nil ? [.page, .models] : [.page]
    }
    
    private var rows: [Row] {
        guard let session else {
            return [.target]
        }
        let translated = session.translationState.translatedTo
        if translated == target, chosenSource == nil {
            return [.source, .target, .restore]
        }
        return translated == nil ? [.source, .target, .translate] : [.source, .target, .translate, .restore]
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
        title = session == nil ? NSLocalizedString("Translation", comment: "") : NSLocalizedString("Translate Page", comment: "")
        if session != nil {
            navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(close))
        }
        status = NSLocalizedString("Loading languages…", comment: "")
        Task { @MainActor in
            do {
                let languages = try await TranslationsController.languages()
                let localized = { (language: TranslationLanguage) in
                    TranslationLanguage(code: language.code, name: Self.localizedName(language.code, language.name))
                }
                (sources, targets) = (languages.sources.map(localized), languages.targets.map(localized))
                status = nil
                tableView.reloadData()
                if session == nil {
                    models = try await TranslationsController.models()
                }
            } catch {
                status = String(format: NSLocalizedString("Couldn’t load languages: %@", comment: ""), error.localizedDescription)
            }
            tableView.reloadData()
        }
    }
    
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        fitSheet()
    }
    
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if #available(iOS 16.0, *) {
            navigationController?.sheetPresentationController?.invalidateDetents()
        }
    }
    
    /// The page sheet is only as tall as its few rows.
    private func fitSheet() {
        guard session != nil, #available(iOS 15.0, *),
              let sheet = navigationController?.sheetPresentationController else {
            return
        }
        guard #available(iOS 16.0, *) else {
            sheet.detents = [.medium()]
            return
        }
        sheet.animateChanges {
            sheet.detents = [.custom { [weak self] _ in
                guard let self else {
                    return nil
                }
                let bar = navigationController?.navigationBar.frame.maxY ?? 0
                return bar + tableView.contentSize.height
            }]
        }
    }
    
    @objc private func close() {
        dismiss(animated: true)
    }
    
    private func name(of code: String) -> String {
        return Self.localizedName(code, (targets + sources).first { $0.code == code }?.name)
    }
    
    private func sizeText(_ bytes: Int64) -> String {
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
    
    private var downloadedModels: [TranslationModel] {
        return models.filter(\.isDownloaded).sorted { name(of: $0.code) < name(of: $1.code) }
    }
    
    // MARK: - Actions
    
    private func pickLanguage(_ languages: [TranslationLanguage], selected: String?, then: @escaping (String) -> Void) {
        let picker = TranslationLanguagePicker(languages: languages, selected: selected) { [weak self] code in
            then(code)
            self?.status = nil
            self?.tableView.reloadData()
        }
        if session != nil, #available(iOS 15.0, *), let sheet = navigationController?.sheetPresentationController {
            sheet.animateChanges {
                sheet.detents = [.large()]
            }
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
            status = NSLocalizedString("The page is already in that language.", comment: "")
            tableView.reloadData()
            return
        }
        Task { @MainActor in
            let size = (try? await TranslationsController.downloadSize(from: source, to: target)) ?? 0
            guard size > 0 else {
                return run(session, from: source)
            }
            confirm(String(format: NSLocalizedString("Download %@ of language models?", comment: ""), sizeText(size)), action: NSLocalizedString("Download and Translate", comment: "")) { [weak self] in
                self?.run(session, from: source)
            }
        }
    }
    
    private func run(_ session: GeckoSession, from source: String) {
        busy = "page"
        status = NSLocalizedString("Translating… the first time waits for the model download.", comment: "")
        tableView.reloadData()
        Task { @MainActor in
            do {
                try await session.translate(from: source, to: target)
                dismiss(animated: true)
            } catch {
                status = String(format: NSLocalizedString("Translation failed: %@", comment: ""), error.localizedDescription)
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
    
    private func addModel() {
        let missing = models.filter { !$0.isDownloaded }
        let languages = missing.map { TranslationLanguage(code: $0.code, name: "\(name(of: $0.code)) · \(sizeText($0.size))") }
        pickLanguage(languages, selected: nil) { [weak self] code in
            if let model = missing.first(where: { $0.code == code }) {
                self?.change(model)
            }
        }
    }
    
    private func delete(_ model: TranslationModel) {
        confirm(String(format: NSLocalizedString("Delete the %@ language model?", comment: ""), name(of: model.code)), action: "刪除") { [weak self] in
            self?.change(model)
        }
    }
    
    /// Downloads a missing model, or deletes a downloaded one.
    private func change(_ model: TranslationModel) {
        guard busy == nil else {
            return
        }
        busy = model.code
        tableView.reloadData()
        Task { @MainActor in
            do {
                if model.isDownloaded {
                    try await TranslationsController.delete(language: model.code)
                } else {
                    try await TranslationsController.download(language: model.code)
                }
                models = try await TranslationsController.models()
                status = nil
            } catch {
                status = error.localizedDescription
            }
            busy = nil
            tableView.reloadData()
        }
    }
    
    private func confirm(_ title: String, action: String, then: @escaping () -> Void) {
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel))
        alert.addAction(UIAlertAction(title: action, style: .default) { _ in then() })
        present(alert, animated: true)
    }
    
    // MARK: - Table
    
    override func numberOfSections(in tableView: UITableView) -> Int {
        return sections.count
    }
    
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch sections[section] {
        case .page: return rows.count
        case .models: return downloadedModels.count + 1
        }
    }
    
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        return sections[section] == .models ? NSLocalizedString("Language Models", comment: "") : nil
    }
    
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch sections[section] {
        case .page: return status
        case .models: return NSLocalizedString("Translation runs on this phone; page content is not sent anywhere.", comment: "")
        }
    }
    
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        let actionColor = busy == nil ? view.tintColor : .secondaryLabel
        switch sections[indexPath.section] {
        case .page:
            switch rows[indexPath.row] {
            case .source:
                cell.textLabel?.text = NSLocalizedString("Original Language", comment: "")
                cell.detailTextLabel?.text = source.map { name(of: $0) } ?? NSLocalizedString("Choose", comment: "")
                cell.accessoryType = .disclosureIndicator
            case .target:
                cell.textLabel?.text = NSLocalizedString("Translate Into", comment: "")
                cell.detailTextLabel?.text = name(of: target)
                cell.accessoryType = .disclosureIndicator
            case .translate:
                cell.textLabel?.text = NSLocalizedString("Translate", comment: "")
                cell.textLabel?.textColor = actionColor
            case .restore:
                cell.textLabel?.text = NSLocalizedString("Show Original", comment: "")
                cell.textLabel?.textColor = actionColor
            }
        case .models:
            guard indexPath.row < downloadedModels.count else {
                cell.textLabel?.text = NSLocalizedString("Download a Language…", comment: "")
                cell.textLabel?.textColor = actionColor
                if busy != nil {
                    let spinner = UIActivityIndicatorView(style: .medium)
                    spinner.startAnimating()
                    cell.accessoryView = spinner
                }
                return cell
            }
            let model = downloadedModels[indexPath.row]
            cell.textLabel?.text = name(of: model.code)
            cell.detailTextLabel?.text = sizeText(model.size)
        }
        return cell
    }
    
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section] {
        case .page:
            switch rows[indexPath.row] {
            case .source: pickLanguage(sources, selected: source) { [weak self] in self?.chosenSource = $0 }
            case .target: pickLanguage(targets, selected: target) { [weak self] in self?.target = $0 }
            case .translate: translate()
            case .restore: restore()
            }
        case .models:
            guard busy == nil else {
                return
            }
            if indexPath.row < downloadedModels.count {
                delete(downloadedModels[indexPath.row])
            } else {
                addModel()
            }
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
        title = NSLocalizedString("Choose Language", comment: "")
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
