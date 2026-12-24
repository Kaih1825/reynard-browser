//
//  CellularDataCoordinator.swift
//  Reynard
//

import Network
import UIKit

/// iOS refuses new connections to the loopback VPN on cellular data, but an already
/// open tunnel keeps working. When Reynard launches without Wi-Fi and cannot build
/// the tunnel, this turns cellular data off with a shortcut, builds the tunnel, and
/// turns it back on. Main thread only.
final class CellularDataCoordinator {
    static let shared = CellularDataCoordinator()
    static let dataOffShortcut = "ReynardDataOff"
    static let dataOnShortcut = "ReynardDataOn"
    
    private enum Stage {
        case idle, firstTry, waitingForDataOff, retrying, waitingForDataOn, done
    }
    
    private var stage = Stage.done
    private var didLeaveApp = false
    private var hasWiFi = false
    private var heldNotifications: [Notification] = []
    private var heldSince: Date?
    private var deliver: ((Notification) -> Void)?
    private var prepareTunnel: (() throws -> Void)?
    private let wifiMonitor = NWPathMonitor(requiredInterfaceType: .wifi)
    private let tunnelQueue = DispatchQueue(label: "com.minh-ton.Reynard.CellularDataCoordinator.TunnelQueue", qos: .userInitiated)
    
    private init() {}
    
    func start(prepareTunnel: @escaping () throws -> Void, deliver: @escaping (Notification) -> Void) {
        guard stage == .done, self.deliver == nil else {
            return
        }
        
        self.deliver = deliver
        self.prepareTunnel = prepareTunnel
        stage = .idle
        
        wifiMonitor.pathUpdateHandler = { [weak self] path in
            self?.hasWiFi = path.status == .satisfied
        }
        wifiMonitor.start(queue: .main)
        
        NotificationCenter.default.addObserver(self, selector: #selector(applicationDidEnterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(applicationDidBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
    }
    
    /// Tab processes only wait 5 s for JIT, so they are held until the tunnel exists.
    func hold(_ notification: Notification) -> Bool {
        guard stage != .done else {
            return false
        }
        
        if heldSince == nil {
            heldSince = Date()
        }
        heldNotifications.append(notification)
        return true
    }
    
    @objc private func applicationDidEnterBackground() {
        didLeaveApp = true
    }
    
    @objc private func applicationDidBecomeActive() {
        switch stage {
        case .idle:
            stage = .firstTry
            buildTunnel(attempts: 1) { connected in
                if connected || self.hasWiFi {
                    self.finish()
                } else {
                    self.runShortcut(Self.dataOffShortcut, then: .waitingForDataOff)
                }
            }
        case .waitingForDataOff where didLeaveApp:
            stage = .retrying
            buildTunnel(attempts: 5) { _ in
                // Cellular data goes back on even if the tunnel failed.
                self.runShortcut(Self.dataOnShortcut, then: .waitingForDataOn)
            }
        case .waitingForDataOn where didLeaveApp:
            finish()
        default:
            break
        }
    }
    
    private func buildTunnel(attempts: Int, completion: @escaping (Bool) -> Void) {
        tunnelQueue.async {
            var connected = true
            do {
                try self.prepareTunnel?()
            } catch {
                connected = false
            }
            
            DispatchQueue.main.async {
                guard !connected, attempts > 1 else {
                    completion(connected)
                    return
                }
                
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    self.buildTunnel(attempts: attempts - 1, completion: completion)
                }
            }
        }
    }
    
    private func runShortcut(_ name: String, then next: Stage) {
        stage = next
        didLeaveApp = false
        
        // reynard://jit carries no page to open, so Reynard only comes to the front.
        let back = "reynard%3A%2F%2Fjit"
        guard let url = URL(string: "shortcuts://x-callback-url/run-shortcut?name=\(name)&x-success=\(back)&x-cancel=\(back)&x-error=\(back)") else {
            finish()
            return
        }
        
        UIApplication.shared.open(url, options: [:]) { opened in
            if !opened {
                self.finish()
            }
        }
    }
    
    private func finish() {
        guard stage != .done else {
            return
        }
        
        stage = .done
        wifiMonitor.cancel()
        
        let notifications = heldNotifications
        heldNotifications = []
        guard !notifications.isEmpty else {
            return
        }
        
        if let heldSince, -heldSince.timeIntervalSinceNow < 3 {
            notifications.forEach { deliver?($0) }
        } else {
            // Too late for these processes: restart them so the new ones get JIT.
            KillContentProcesses()
        }
    }
}
