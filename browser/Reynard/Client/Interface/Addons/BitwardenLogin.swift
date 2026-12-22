//
//  BitwardenLogin.swift
//  Reynard
//
//  Signs in to the user's Bitwarden server once, to obtain the user key that
//  Face ID will release later. Tokens from the server are discarded at once.
//

import UIKit

enum BitwardenLoginError: Error {
    case insecureServer
    case wrongPassword
    case twoFactorRequired
    case unsupportedTwoFactor
    case unexpectedAnswer
    case keychain(OSStatus)
    
    var message: String {
        switch self {
        case .insecureServer:
            return NSLocalizedString("The server address must start with https://.", comment: "")
        case .wrongPassword:
            return NSLocalizedString("The email or master password is wrong.", comment: "")
        case .unsupportedTwoFactor, .twoFactorRequired:
            return NSLocalizedString("Your account uses a two-step login method that isn’t supported here.", comment: "")
        case .unexpectedAnswer:
            return NSLocalizedString("The server didn’t answer as expected.", comment: "")
        case .keychain(let status):
            return "Keychain \(status)"
        }
    }
}

struct BitwardenLogin {
    let server: URL
    let email: String
    let password: String
    
    // An address without a scheme is taken as https. Plain http only reaches this device.
    static func serverURL(_ text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") {
            text.removeLast()
        }
        if !text.contains("://") {
            text = "https://" + text
        }
        guard let url = URL(string: text), let host = url.host else {
            return nil
        }
        let local = host == "127.0.0.1" || host == "localhost"
        return url.scheme == "https" || (local && url.scheme == "http") ? url : nil
    }
    
    // Saves the user key to the keychain. Only an authenticator app code is handled.
    func saveUserKey(code: String?) async throws {
        var kdf = try await keyDerivation()
        let email = email, password = password
        let hash = try await Self.derive { rbw_password_hash(email, password, &kdf) }
        
        var form = [
            "grant_type": "password",
            "username": email,
            "password": hash,
            "scope": "api offline_access",
            "client_id": "web",
            "deviceType": "1",
            "deviceIdentifier": Self.deviceIdentifier,
            "deviceName": "Reynard",
        ]
        if let code {
            form["twoFactorProvider"] = "0"
            form["twoFactorToken"] = code
        }
        let body = form.map { "\(Self.escape($0.key))=\(Self.escape($0.value))" }.joined(separator: "&")
        let (status, answer) = try await post(
            "identity/connect/token",
            contentType: "application/x-www-form-urlencoded",
            body: Data(body.utf8)
        )
        
        guard status == 200 else {
            if let providers = answer["twofactorproviders2"] as? [String: Any] {
                throw providers["0"] != nil ? BitwardenLoginError.twoFactorRequired : .unsupportedTwoFactor
            }
            throw status == 400 ? BitwardenLoginError.wrongPassword : .unexpectedAnswer
        }
        guard let wrapped = answer["key"] as? String,
              let token = answer["access_token"] as? String,
              let userID = Self.userID(fromToken: token) else {
            throw BitwardenLoginError.unexpectedAnswer
        }
        let userKey = try await Self.derive { rbw_user_key(email, password, &kdf, wrapped) }
        let saved = BitwardenKeyStore.save(userKey, userID: userID)
        guard saved == errSecSuccess else {
            throw BitwardenLoginError.keychain(saved)
        }
    }
    
    private func keyDerivation() async throws -> RbwKdf {
        let body = try JSONSerialization.data(withJSONObject: ["email": email])
        let (status, answer) = try await post(
            "identity/accounts/prelogin",
            contentType: "application/json",
            body: body
        )
        func number(_ name: String) -> UInt32 {
            return (answer[name] as? NSNumber)?.uint32Value ?? 0
        }
        guard status == 200, number("kdfiterations") > 0 else {
            throw BitwardenLoginError.unexpectedAnswer
        }
        return RbwKdf(
            kind: number("kdf"),
            iterations: number("kdfiterations"),
            memory: number("kdfmemory"),
            parallelism: number("kdfparallelism")
        )
    }
    
    // Key derivation is deliberately slow, so it stays off the main thread.
    private static func derive(_ work: @escaping () -> UnsafeMutablePointer<CChar>?) async throws -> String {
        let value: String? = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let result = work() else {
                    continuation.resume(returning: nil)
                    return
                }
                let text = String(cString: result)
                rbw_string_free(result)
                continuation.resume(returning: text)
            }
        }
        guard let value else {
            throw BitwardenLoginError.wrongPassword
        }
        return value
    }
    
    // Returns the answer with lowercased names: servers differ in how they capitalise them.
    private func post(_ path: String, contentType: String, body: Data) async throws -> (Int, [String: Any]) {
        var request = URLRequest(url: server.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(
            Data(email.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: ""),
            forHTTPHeaderField: "Auth-Email"
        )
        let session = URLSession(configuration: .ephemeral, delegate: RedirectRefuser(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { continuation in
            session.dataTask(with: request) { data, response, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let object = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
                let answer = Dictionary(object.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
                continuation.resume(returning: ((response as? HTTPURLResponse)?.statusCode ?? 0, answer))
            }.resume()
        }
    }
    
    private static var deviceIdentifier: String {
        let name = "bitwardenDeviceIdentifier"
        if let saved = UserDefaults.standard.string(forKey: name) {
            return saved
        }
        let identifier = UUID().uuidString.lowercased()
        UserDefaults.standard.set(identifier, forKey: name)
        return identifier
    }
    
    private static func escape(_ text: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }
    
    // The extension names the account by the token's subject.
    private static func userID(fromToken token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else {
            return nil
        }
        var payload = parts[1]
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return claims["sub"] as? String
    }
}

// A redirect could carry the password hash to another host.
private final class RedirectRefuser: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

@MainActor
enum BitwardenLoginPrompt {
    static func present(from host: UIViewController, finished: @escaping () -> Void) {
        let alert = UIAlertController(
            title: NSLocalizedString("Sign in to Bitwarden", comment: ""),
            message: NSLocalizedString("Your master password is used once on this device and is not saved.", comment: ""),
            preferredStyle: .alert
        )
        alert.addTextField {
            $0.placeholder = NSLocalizedString("Server address", comment: "")
            $0.keyboardType = .URL
            $0.autocapitalizationType = .none
            $0.autocorrectionType = .no
        }
        alert.addTextField {
            $0.placeholder = NSLocalizedString("Email", comment: "")
            $0.keyboardType = .emailAddress
            $0.autocapitalizationType = .none
            $0.autocorrectionType = .no
        }
        alert.addTextField {
            $0.placeholder = NSLocalizedString("Master password", comment: "")
            $0.isSecureTextEntry = true
        }
        alert.addAction(UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel) { _ in
            finished()
        })
        alert.addAction(UIAlertAction(title: NSLocalizedString("Sign In", comment: ""), style: .default) { [weak alert, weak host] _ in
            let fields = alert?.textFields ?? []
            guard let host, fields.count == 3 else {
                finished()
                return
            }
            guard let server = BitwardenLogin.serverURL(fields[0].text ?? "") else {
                fail(BitwardenLoginError.insecureServer.message, on: host, finished: finished)
                return
            }
            let login = BitwardenLogin(
                server: server,
                email: (fields[1].text ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                password: fields[2].text ?? ""
            )
            run(login, code: nil, on: host, finished: finished)
        })
        host.present(alert, animated: true)
    }
    
    private static func run(
        _ login: BitwardenLogin,
        code: String?,
        on host: UIViewController,
        finished: @escaping () -> Void
    ) {
        let progress = UIAlertController(
            title: NSLocalizedString("Signing In…", comment: ""),
            message: nil,
            preferredStyle: .alert
        )
        host.present(progress, animated: true) {
            Task { @MainActor in
                let result: Error?
                do {
                    try await login.saveUserKey(code: code)
                    result = nil
                } catch {
                    result = error
                }
                progress.dismiss(animated: true) {
                    switch result {
                    case nil:
                        finished()
                    case BitwardenLoginError.twoFactorRequired? where code == nil:
                        askCode(login, on: host, finished: finished)
                    case let error as BitwardenLoginError:
                        fail(error.message, on: host, finished: finished)
                    case let error?:
                        fail(error.localizedDescription, on: host, finished: finished)
                    }
                }
            }
        }
    }
    
    private static func askCode(_ login: BitwardenLogin, on host: UIViewController, finished: @escaping () -> Void) {
        let alert = UIAlertController(
            title: NSLocalizedString("Two-step login code", comment: ""),
            message: nil,
            preferredStyle: .alert
        )
        alert.addTextField {
            $0.keyboardType = .asciiCapableNumberPad
            $0.textContentType = .oneTimeCode
        }
        alert.addAction(UIAlertAction(title: NSLocalizedString("Cancel", comment: ""), style: .cancel) { _ in
            finished()
        })
        alert.addAction(UIAlertAction(title: NSLocalizedString("Sign In", comment: ""), style: .default) { [weak alert, weak host] _ in
            guard let host else { return }
            run(login, code: alert?.textFields?.first?.text ?? "", on: host, finished: finished)
        })
        host.present(alert, animated: true)
    }
    
    private static func fail(_ message: String, on host: UIViewController, finished: @escaping () -> Void) {
        let alert = UIAlertController(
            title: NSLocalizedString("Couldn’t Set Up Face ID", comment: ""),
            message: message,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default) { _ in
            finished()
        })
        host.present(alert, animated: true)
    }
}
