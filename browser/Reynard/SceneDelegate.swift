//
//  SceneDelegate.swift
//  Reynard
//
//  Created by Minh Ton on 1/2/26.
//

import UIKit

class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var browserWindow: BrowserWindow?
    
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = (scene as? UIWindowScene) else { return }
        
        let draggedTabID = connectionOptions.userActivities.lazy.compactMap(\.draggedTabID).first
        let browserWindow = BrowserWindowManager.shared.connect(windowScene, draggedTabID: draggedTabID)
        window = browserWindow.window
        self.browserWindow = browserWindow
        
        handleIncomingURLContexts(connectionOptions.urlContexts)
    }
    
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        handleIncomingURLContexts(URLContexts)
    }
    
    func sceneDidDisconnect(_ scene: UIScene) {
        guard let browserWindow else {
            return
        }
        
        BrowserWindowManager.shared.disconnect(browserWindow)
        self.browserWindow = nil
        window = nil
    }
    
    func sceneDidBecomeActive(_ scene: UIScene) {
        guard let browserWindow else {
            return
        }
        
        BrowserWindowManager.shared.activate(browserWindow)
        browserWindow.sceneDidBecomeActive()
        HiddenProfile.sceneDidBecomeActive()
    }
    
    func sceneWillResignActive(_ scene: UIScene) {
        HiddenProfile.sceneWillResignActive()
        browserWindow?.sceneWillResignActive()
    }
    
    func windowScene(
        _ windowScene: UIWindowScene,
        didUpdate previousCoordinateSpace: UICoordinateSpace,
        interfaceOrientation previousInterfaceOrientation: UIInterfaceOrientation,
        traitCollection previousTraitCollection: UITraitCollection
    ) {
        browserWindow?.interfaceOrientationDidChange(to: windowScene.interfaceOrientation)
    }
    
    func sceneWillEnterForeground(_ scene: UIScene) {
        browserWindow?.setForeground(true)
    }
    
    func sceneDidEnterBackground(_ scene: UIScene) {
        HiddenProfile.exit()
        browserWindow?.setForeground(false)
    }
    
    private func handleIncomingURLContexts(_ urlContexts: Set<UIOpenURLContext>) {
        if let incomingURL = urlContexts.first?.url,
           incomingURL.scheme?.lowercased() == "reynard",
           incomingURL.host == "webapp" {
            let components = URLComponents(url: incomingURL, resolvingAgainstBaseURL: false)
            if let id = components?.queryItems?.first(where: { $0.name == "id" })?.value {
                browserWindow?.openWebApp(id: id)
            }
            return
        }
        
        guard let incomingURL = urlContexts.first?.url,
              let browserInput = browserInput(from: incomingURL) else {
            return
        }
        
        browserWindow?.openExternalInput(browserInput)
    }
    
    private func browserInput(from incomingURL: URL) -> String? {
        guard let scheme = incomingURL.scheme?.lowercased() else {
            return nil
        }
        
        if scheme == "http" || scheme == "https" {
            return incomingURL.absoluteString
        }
        
        guard scheme == "reynard",
              let components = URLComponents(url: incomingURL, resolvingAgainstBaseURL: false),
              let input = components.queryItems?.first(where: { $0.name == "url" })?.value else {
            return nil
        }
        
        return unencodedAddress(in: incomingURL) ?? input
    }
    
    /// `reynard://open?url=https://a.com/?x=1&y=2`, with the address pasted in as it
    /// is: everything after `url=` belongs to it, `&` included. An encoded address
    /// starts with `https%3A` and is left to the normal query parsing.
    private func unencodedAddress(in incomingURL: URL) -> String? {
        let link = incomingURL.absoluteString
        guard let marker = link.range(of: "?url=") else {
            return nil
        }
        
        let rest = String(link[marker.upperBound...])
        let lowercased = rest.lowercased()
        return lowercased.hasPrefix("http://") || lowercased.hasPrefix("https://") ? rest : nil
    }
}
