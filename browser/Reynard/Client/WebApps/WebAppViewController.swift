//
//  WebAppViewController.swift
//  Reynard
//

import GeckoView
import UIKit

/// One web app on its own, with only a slim bar to go back or return to the
/// browser. It shares cookies with normal tabs.
final class WebAppViewController: UIViewController, NavigationDelegate, ContentDelegate {
    private let app: WebApp
    private let session = GeckoSession()
    private let geckoView = GeckoView(frame: .zero)
    private let backButton = UIButton(type: .system)
    private let titleLabel = UILabel()
    
    var appID: String { app.id }
    
    init(app: WebApp) {
        self.app = app
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        
        backButton.setImage(UIImage(systemName: "chevron.backward"), for: .normal)
        backButton.accessibilityLabel = NSLocalizedString("Back", comment: "")
        backButton.isEnabled = false
        backButton.addTarget(self, action: #selector(goBack), for: .touchUpInside)
        
        let closeButton = UIButton(type: .system)
        closeButton.setImage(UIImage(systemName: "xmark"), for: .normal)
        closeButton.accessibilityLabel = NSLocalizedString("Return to Browser", comment: "")
        closeButton.addTarget(self, action: #selector(close), for: .touchUpInside)
        
        titleLabel.font = .preferredFont(forTextStyle: .footnote)
        titleLabel.textColor = .secondaryLabel
        titleLabel.textAlignment = .center
        titleLabel.text = app.name
        
        let bar = UIStackView(arrangedSubviews: [backButton, titleLabel, closeButton])
        bar.translatesAutoresizingMaskIntoConstraints = false
        geckoView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)
        view.addSubview(geckoView)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            bar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 8),
            bar.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -8),
            bar.heightAnchor.constraint(equalToConstant: 36),
            backButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            geckoView.topAnchor.constraint(equalTo: bar.bottomAnchor),
            geckoView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            geckoView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            geckoView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])
        
        session.navigationDelegate = self
        session.contentDelegate = self
        session.open()
        geckoView.session = session
        session.setActive(true)
        session.setFocused(true)
        session.load(app.url.absoluteString)
    }
    
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed {
            geckoView.session = nil
            session.close()
        }
    }
    
    @objc private func goBack() {
        session.goBack()
    }
    
    @objc private func close() {
        dismiss(animated: true)
    }
    
    // MARK: - Delegates
    
    func onLocationChange(session: GeckoSession, url: String?, permissions: [ContentPermission]) {
        guard let host = url.flatMap(URL.init(string:))?.host else {
            return
        }
        // Show the host once the page has left the site that was saved.
        titleLabel.text = host == app.url.host ? app.name : host
    }
    
    func onCanGoBack(session: GeckoSession, canGoBack: Bool) {
        backButton.isEnabled = canGoBack
    }
    
    func onNewSession(session: GeckoSession, uri: String, windowId: String, target: LoadRequestTarget) async -> GeckoSession? {
        // No second window here: follow the link in place.
        session.load(uri)
        return nil
    }
    
    func onCrash(session: GeckoSession) {
        dismiss(animated: true)
    }
}
