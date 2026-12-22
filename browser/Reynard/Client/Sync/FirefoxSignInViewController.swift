//
//  FirefoxSignInViewController.swift
//  Reynard
//
//  Mozilla's own sign-in page in a system web view. The password is typed into
//  that page; Reynard only receives the account's "web channel" messages.
//

import UIKit
import WebKit

final class FirefoxSignInViewController: UIViewController, WKScriptMessageHandler {
    private static let host = "accounts.firefox.com"
    private static let handlerName = "accounts"
    private static let script = """
        window.addEventListener("WebChannelMessageToChrome", function (event) {
          window.webkit.messageHandlers.accounts.postMessage({ detail: event.detail });
        });
        """

    private var webView: WKWebView!
    private let onSignedIn: () -> Void

    init(onSignedIn: @escaping () -> Void) {
        self.onSignedIn = onSignedIn
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = Self.host
        view.backgroundColor = .systemBackground

        let configuration = WKWebViewConfiguration()
        // No cookies survive the sign-in screen.
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.script, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        configuration.userContentController.add(self, name: Self.handlerName)
        webView = WKWebView(frame: view.bounds, configuration: configuration)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(webView)

        SyncAccount.shared.beginSignIn { [weak self] result in
            switch result {
            case .success(let url):
                self?.webView.load(URLRequest(url: url))
            case .failure(let error):
                self?.showError(error)
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent {
            webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.handlerName)
        }
    }

    // MARK: - Web Channel

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        // Only the top page of the account server may drive the account.
        let origin = message.frameInfo.securityOrigin
        guard message.frameInfo.isMainFrame, origin.protocol == "https", origin.host == Self.host else {
            return
        }

        guard let body = message.body as? [String: Any],
              let detail = Self.object(from: body["detail"]),
              let request = detail["message"] as? [String: Any],
              let command = request["command"] as? String else {
            return
        }

        let channel = detail["id"] as? String ?? "account_updates"
        let messageID = request["messageId"]
        let data = request["data"] as? [String: Any]

        switch command {
        case "fxaccounts:fxa_status":
            reply(to: channel, messageID: messageID, command: command, data: [
                "capabilities": ["choose_what_to_sync": true, "engines": ["bookmarks", "history", "tabs"]],
            ])
        case "fxaccounts:can_link_account":
            reply(to: channel, messageID: messageID, command: command, data: ["ok": true])
        case "fxaccounts:login":
            if let data, let json = try? JSONSerialization.data(withJSONObject: data),
               let string = String(data: json, encoding: .utf8) {
                SyncAccount.shared.handleWebChannelLogin(string)
            }
        case "fxaccounts:oauth_login":
            guard let code = data?["code"] as? String, let state = data?["state"] as? String else {
                return
            }
            SyncAccount.shared.finishSignIn(code: code, state: state) { [weak self] result in
                switch result {
                case .success:
                    self?.onSignedIn()
                    self?.navigationController?.popViewController(animated: true)
                case .failure(let error):
                    self?.showError(error)
                }
            }
        default:
            break
        }
    }

    private static func object(from value: Any?) -> [String: Any]? {
        if let object = value as? [String: Any] {
            return object
        }
        guard let data = (value as? String)?.data(using: .utf8) else {
            return nil
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private func reply(to channel: String, messageID: Any?, command: String, data: [String: Any]) {
        guard let messageID else {
            return
        }
        let message: [String: Any] = [
            "id": channel,
            "message": ["messageId": messageID, "command": command, "data": data],
        ]
        guard let json = try? JSONSerialization.data(withJSONObject: message),
              let detail = String(data: json, encoding: .utf8),
              // The page expects a string, so encode the JSON once more as a JavaScript literal.
              let quoted = try? JSONSerialization.data(withJSONObject: [detail]),
              let literal = String(data: quoted, encoding: .utf8) else {
            return
        }
        webView.evaluateJavaScript(
            "window.dispatchEvent(new CustomEvent('WebChannelMessageToContent', { detail: \(literal)[0] }));"
        )
    }

    private func showError(_ error: Error) {
        let alert = UIAlertController(title: NSLocalizedString("Sign-In Failed", comment: ""), message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default))
        present(alert, animated: true)
    }
}
