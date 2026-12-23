//
//  HiddenProfile.swift
//  Reynard
//
//  A second browsing identity behind Face ID: its own tabs, history, bookmarks,
//  cookies and cache, shown in a window laid over the ordinary one. Add-ons are
//  shared. Leaving the app always returns to the ordinary profile.
//

import GeckoView
import LocalAuthentication
import ObjectiveC
import UIKit

enum HiddenProfile {
    /// Gecko's storage partition for hidden tabs ("gvctx" + hex of "hidden").
    static let contextID = "gvctx68696464656e"
    static let folderName = "HiddenAppData"
    static let ordinaryFolderName = "AppData"
    private static let enabledKey = "HiddenProfile.Enabled"
    private static let hidesMediaKey = "HiddenProfile.HidesMedia"
    
    private(set) static var isActive = false
    
    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }
    
    static var hidesMedia: Bool {
        get { UserDefaults.standard.object(forKey: hidesMediaKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: hidesMediaKey) }
    }
    
    // MARK: - Stores
    
    private static let storeLock = NSRecursiveLock()
    private static var stores: [ObjectIdentifier: AnyObject] = [:]
    
    /// The hidden profile's own instance of a store, made on first use.
    static func store<Store: AnyObject>(_ make: () -> Store) -> Store {
        storeLock.lock()
        defer { storeLock.unlock() }
        let key = ObjectIdentifier(Store.self)
        if let existing = stores[key] as? Store {
            return existing
        }
        let store = make()
        stores[key] = store
        return store
    }
    
    static func existingStore<Store: AnyObject>() -> Store? {
        storeLock.lock()
        defer { storeLock.unlock() }
        return stores[ObjectIdentifier(Store.self)] as? Store
    }
    
    // MARK: - Entering and Leaving
    
    private static var window: BrowserWindow?
    private static weak var ordinaryWindow: UIWindow?
    private static var cover: UIView?
    private static var isAuthenticating = false
    private static var tabsButtonTaps = 0
    private static var tabsButtonWork: DispatchWorkItem?
    
    static var canUseFaceID: Bool {
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }
    
    static func requestEntry(from view: UIView) {
        guard isEnabled, !isActive, !isAuthenticating, let scene = view.window?.windowScene else {
            return
        }
        
        let context = LAContext()
        // Biometrics only: no passcode button.
        context.localizedFallbackTitle = ""
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else {
            return
        }
        
        let ordinary = view.window
        isAuthenticating = true
        context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: NSLocalizedString("Continue", comment: "")) { success, _ in
            DispatchQueue.main.async {
                isAuthenticating = false
                if success, scene.activationState != .background {
                    enter(scene, over: ordinary)
                }
            }
        }
    }
    
    private static func enter(_ scene: UIWindowScene, over ordinary: UIWindow?) {
        guard !isActive else {
            return
        }
        
        ordinaryWindow = ordinary
        BrowserWindowManager.shared.browsers.forEach { $0.sessionManager.setApplicationForeground(false) }
        isActive = true
        
        // Everything the new window reads now comes from the hidden stores.
        let startup = TabStartup(windowID: TabManagementStore.shared.windowID(forSceneID: "hidden"), transfer: nil)
        let hidden = BrowserWindow(windowScene: scene, startup: startup)
        hidden.window.windowLevel = .normal + 1
        hidden.window.tintColor = .systemPurple
        window = hidden
        BrowserWindowManager.shared.add(hidden)
        hidden.sceneDidBecomeActive()
    }
    
    static func exit() {
        guard isActive, let hidden = window else {
            return
        }
        
        hidden.setForeground(false)
        hidden.browser.tabManager.persistState()
        hidden.browser.tabManager.discardAllTabs()
        BrowserWindowManager.shared.remove(hidden)
        hidden.window.isHidden = true
        hidden.window.rootViewController = nil
        window = nil
        cover = nil
        isActive = false
        
        ordinaryWindow?.makeKeyAndVisible()
        BrowserWindowManager.shared.browsers.forEach { $0.sessionManager.setApplicationForeground(true) }
        // Come back to a page, not to the private screen the entrance is on.
        if let browser = BrowserWindowManager.shared.browsers.first(where: { $0.viewIfLoaded?.window === ordinaryWindow }) {
            browser.tabManager.selectLastRegularTab()
            browser.setTabOverviewVisible(false, animated: false)
        }
        // Anything the ordinary screen reloaded meanwhile read the hidden stores.
        for name: Notification.Name in [.bookmarkStoreDidChange, .historyStoreDidChange, .recentlyClosedTabsDidChange, .downloadStoreDidChange] {
            NotificationCenter.default.post(name: name, object: nil)
        }
    }
    
    /// Keeps hidden pages out of the app switcher while the app is being left.
    static func sceneWillResignActive() {
        guard isActive, cover == nil, let window = window?.window else {
            return
        }
        
        let view = UIView(frame: window.bounds)
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.backgroundColor = .systemBackground
        window.addSubview(view)
        cover = view
    }
    
    static func sceneDidBecomeActive() {
        cover?.removeFromSuperview()
        cover = nil
        window?.sceneDidBecomeActive()
    }
    
    /// In the hidden profile the tabs button waits briefly: three taps leave.
    static func tabsButtonTapped(openOverview: @escaping () -> Void) {
        tabsButtonWork?.cancel()
        tabsButtonTaps += 1
        if tabsButtonTaps >= 3 {
            tabsButtonTaps = 0
            exit()
            return
        }
        
        let work = DispatchWorkItem {
            tabsButtonTaps = 0
            openOverview()
        }
        tabsButtonWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }
    
    // MARK: - Rebuild
    
    static func rebuild() {
        guard !isActive else {
            return
        }
        
        let downloads: DownloadManager? = existingStore()
        downloads?.cancelAll()
        storeLock.lock()
        stores.removeAll()
        storeLock.unlock()
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: support.appendingPathComponent(folderName, isDirectory: true))
        }
        GeckoRuntime.clearData(forSessionContext: contextID)
    }
}

/// Ten quick taps on the fox ask for Face ID.
final class HiddenProfileTapTrigger: NSObject, UIGestureRecognizerDelegate {
    private static var key: UInt8 = 0
    private weak var target: UIView?
    private var count = 0
    private var lastTap = Date.distantPast
    
    /// Watches `host`, counting only taps that land on `target`.
    static func install(on host: UIView, target: UIView) {
        let trigger = HiddenProfileTapTrigger()
        trigger.target = target
        let recognizer = UITapGestureRecognizer(target: trigger, action: #selector(tapped(_:)))
        recognizer.cancelsTouchesInView = false
        recognizer.delegate = trigger
        host.addGestureRecognizer(recognizer)
        objc_setAssociatedObject(recognizer, &key, trigger, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
    
    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        guard HiddenProfile.isEnabled, !HiddenProfile.isActive, let target,
              sequence(first: target, next: { $0.superview }).allSatisfy({ !$0.isHidden && $0.alpha > 0.01 }),
              target.window != nil,
              target.bounds.insetBy(dx: -12, dy: -12).contains(recognizer.location(in: target)) else {
            count = 0
            return
        }
        
        let now = Date()
        count = now.timeIntervalSince(lastTap) < 1 ? count + 1 : 1
        lastTap = now
        if count >= 10 {
            count = 0
            HiddenProfile.requestEntry(from: target)
        }
    }
    
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return true
    }
}
