//
//  Helper.swift
//  Reynard
//
//  Created by Minh Ton on 25/2/26.
//

import GeckoView
import Foundation
import os.log

private func helperLog(_ step: String) {
    os_log("REYNARD-DIAG helper %d %{public}@", log: .default, type: .default, getpid(), step as NSString)
}

/// Tells a stalled process that is spinning from one that is waiting: CPU time used
/// since the last line. Every 5s for the first minute, afterwards only while busy.
private enum CPUReport {
    private static let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "com.minh-ton.Reynard.Helper.CPUReport"))
    
    private static func usedMilliseconds() -> Int {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let user = Int(usage.ru_utime.tv_sec) * 1000 + Int(usage.ru_utime.tv_usec) / 1000
        let system = Int(usage.ru_stime.tv_sec) * 1000 + Int(usage.ru_stime.tv_usec) / 1000
        return user + system
    }
    
    static func start() {
        var last = usedMilliseconds()
        var reports = 0
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler {
            let used = usedMilliseconds()
            reports += 1
            if reports <= 12 || used - last > 4000 {
                helperLog("cpu \(used - last)ms in last 5s")
            }
            last = used
        }
        timer.resume()
    }
}

@objc private protocol BootstrapPing {
    func ping()
}

@MainActor
private final class ProcessBootstrap {
    private static var connection: NSXPCConnection?
    
    static func start(
        context: NSExtensionContext,
        process: GeckoProcessExtension
    ) throws {
        guard connection == nil else {
            throw NSError(
                domain: "Reynard.ProcessBootstrap",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Gecko child process already started"]
            )
        }
        guard
            let input = context.inputItems.first as? NSExtensionItem,
            let userInfo = input.userInfo,
            let endpoint = userInfo["ReynardXPCListenerEndpoint"] as? NSXPCListenerEndpoint
        else {
            throw NSError(
                domain: "Reynard.ProcessBootstrap",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Missing NSXPC listener endpoint"]
            )
        }
        
        let connection = NSXPCConnection(listenerEndpoint: endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: BootstrapPing.self)
        connection.resume()
        
        guard let xpcConnection = XPCConnectionFromNSXPC(connection) else {
            connection.invalidate()
            throw NSError(
                domain: "Reynard.ProcessBootstrap",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Failed to bridge NSXPCConnection to libxpc"]
            )
        }
        
        self.connection = connection
        helperLog("connected, starting Gecko")
        GeckoRuntime.childMain(xpcConnection: xpcConnection, process: process)
        helperLog("Gecko started")
        (connection.remoteObjectProxyWithErrorHandler({ _ in }) as? BootstrapPing)?.ping()
    }
}

open class BrowserHelper: NSObject, GeckoProcessExtension, NSExtensionRequestHandling {
    public required override init() {
        super.init()
    }
    
    open func beginRequest(with context: NSExtensionContext) {
        helperLog("launched")
        CPUReport.start()
        Task { @MainActor in
            do {
                try ProcessBootstrap.start(context: context, process: self)
            } catch {
                helperLog("failed to start: \(error.localizedDescription)")
                context.cancelRequest(withError: error)
            }
        }
    }
    
    open func lockdownSandbox(_ revision: String) {}
}

@objc(ReynardHelperMain)
final class ReynardHelperMain: BrowserHelper {}
