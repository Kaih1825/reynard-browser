//
//  JITController.swift
//  Reynard
//
//  Created by Minh Ton on 11/3/26.
//

import Foundation
import Darwin
import UIKit
import os.log

/// Diagnostic lines that stay readable in the device log. NSLog arguments show
/// up as <private> there. Never pass URLs or page contents.
func diagLog(_ message: String) {
    os_log("REYNARD-DIAG %{public}@", log: .default, type: .default, message as NSString)
    DiagFile.shared.append(message)
}

/// Keeps the same lines in Library/diag.log, so a stall can be read afterwards
/// without having recorded the device log while it happened.
private final class DiagFile {
    static let shared = DiagFile()
    
    private let queue = DispatchQueue(label: "com.minh-ton.Reynard.DiagFile", qos: .utility)
    private let sizeLimit: UInt64 = 1_000_000
    private let url = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("diag.log")
    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd HH:mm:ss.SSS"
        return formatter
    }()
    
    func append(_ message: String) {
        let date = Date()
        queue.async { [self] in
            let data = Data("\(formatter.string(from: date)) \(message)\n".utf8)
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? nil
            if let size, size > sizeLimit {
                let old = url.deletingLastPathComponent().appendingPathComponent("diag.old.log")
                try? FileManager.default.removeItem(at: old)
                try? FileManager.default.moveItem(at: url, to: old)
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { handle.closeFile() }
                handle.seekToEndOfFile()
                handle.write(data)
            } else {
                try? data.write(to: url)
            }
        }
    }
}

final class JITController {
    static let shared = JITController()
    
    private let attachQueue = DispatchQueue(label: "com.minh-ton.Reynard.JITController.AttachQueue", qos: .userInitiated)
    private let attachWorkQueue = DispatchQueue(label: "com.minh-ton.Reynard.JITController.AttachWorkQueue", qos: .userInitiated, attributes: .concurrent)
    private let watchdogQueue = DispatchQueue(label: "com.minh-ton.Reynard.JITController.WatchdogQueue", qos: .userInitiated)
    private var jitEnabler = JITEnabler()
    private var attachedPIDs: Set<Int32> = []
    private var preflightWatchdogs: [Int32: DispatchWorkItem] = [:]
    private var hasHandledFailure = false
    private var lastReconnect = Date.distantPast
    private var reattachCounts: [Int32: Int] = [:]
    private var lastReattach: [Int32: Date] = [:]
    private var pendingReattachPIDs: Set<Int32> = []
    private var deferredReattachPIDs: Set<Int32> = []
    private var reattachesInFlight: [Int32: UUID] = [:]
    private var isInBackground = false
    private var lastBackgroundedAt: Date?
    private var lastForegroundAt: Date?
    private var lastAwayDuration: TimeInterval?
    private var consecutiveAttachRecoveries = 0
    private var consecutiveUnexpectedEofRestarts = 0
    private var lastContentRestartAt: Date = .distantPast
    private let maxConsecutiveAttachRecoveries = 3
    private(set) var isJITLessModeActive = false
    private var pendingFailureAction: (() -> Void)?
    private let preflightTimeoutSeconds: Int = 5
    private let failurePresentationRetryLimit = 12
    
    // Keep retries short enough to fit inside Gecko's 5s WaitForJITReadySignal.
    private let firstAttachDelays: [TimeInterval] = [0.3, 0.8]
    
    private var watchedPIDs: [Int32: String] = [:]
    private var exitWatcher: DispatchSourceTimer?
    
    private init() {}
    
    // For TrollStore or jailbroken devices
    private func usePtraceJIT() -> Bool {
        getEntitlementValue("com.apple.private.security.no-sandbox")
    }
    
    func start() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleApplicationDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
        
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleChildProcessNotification(_:)),
            name: .geckoRuntimeChildProcessDidStart,
            object: nil
        )
        
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDebugSessionLost(_:)),
            name: Notification.Name("ReynardJITSessionLost"),
            object: nil
        )
        
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDiagMessage(_:)),
            name: Notification.Name("ReynardJITDiag"),
            object: nil
        )
        
        for name in [UIApplication.didEnterBackgroundNotification,
                     UIApplication.willEnterForegroundNotification,
                     UIApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(logApplicationState(_:)),
                name: name,
                object: nil
            )
        }
        
        guard usePtraceJIT() || !isDDIMissing() else {
            hasHandledFailure = true
            presentMissingDDIFailureScreen()
            return
        }
        
        prewarmJITEnabler()
    }
    
    func applySettings() {
        hasHandledFailure = false
        isJITLessModeActive = false
        
        attachQueue.async {
            self.cancelAllPreflightWatchdogs()
            self.attachedPIDs.removeAll()
            self.pendingReattachPIDs.removeAll()
            self.deferredReattachPIDs.removeAll()
            self.reattachesInFlight.removeAll()
            self.reattachCounts.removeAll()
            self.lastReattach.removeAll()
            self.lastForegroundAt = nil
            self.lastAwayDuration = nil
            self.consecutiveAttachRecoveries = 0
            self.consecutiveUnexpectedEofRestarts = 0
            self.lastContentRestartAt = .distantPast
            self.jitEnabler.detachAllJITSessions()
            self.jitEnabler = JITEnabler()
            self.prewarmJITEnabler()
            KillContentProcesses()
        }
    }
    
    private func prewarmJITEnabler() {
        if #available(iOS 17.4, *), !usePtraceJIT(), Prefs.JITSettings.isJITEnabled {
            let jitEnabler = self.jitEnabler
            jitEnabler.usesLoopbackVPN = Prefs.DeveloperSettings.jitWithLoopbackVPNEnabled
            attachWorkQueue.async { jitEnabler.prewarm() }
        }
    }
    
    private func isDDIMissing() -> Bool {
        Prefs.JITSettings.isJITEnabled && !DDIManager.shared.hasRequiredDDIFiles()
    }
    
    private func shouldAttach(to processType: String) -> Bool {
        let normalized = processType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized == "tab"
    }
    
    private func filePath(atPath path: String, withLength length: Int) -> String? {
        guard let file = try? FileManager.default.contentsOfDirectory(atPath: path).first(where: { $0.count == length }) else {
            return nil
        }
        return "\(path)/\(file)"
    }
    
    // Adapted from StikDebug
    private func hasTXMSupport() -> Bool {
        var systemInfo = utsname()
        uname(&systemInfo)
        let hardware = withUnsafePointer(to: &systemInfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(cString: $0)
            }
        }
        
        if #available(iOS 27.0, *) {
            return hardware != "iPad8,11" && hardware != "iPad8,12"
        }
        
        if #available(iOS 26.0, *) {
            let pattern = hardware.hasPrefix("iPad")
            ? #"iPad(\d+),(\d+)"#
            : #"iPhone(\d+),(\d+)"#
            let threshold: Double = hardware.hasPrefix("iPad") ? 14.5 : 14.2
            
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(
                    in: hardware,
                    range: NSRange(hardware.startIndex..., in: hardware)
                  ),
                  let majorRange = Range(match.range(at: 1), in: hardware),
                  let minorRange = Range(match.range(at: 2), in: hardware),
                  let major = Double(hardware[majorRange]),
                  let minor = Double(hardware[minorRange])
            else {
                return false
            }
            
            let divisor = pow(10.0, Double(String(Int(minor)).count))
            let ver = major + (minor / divisor)
            return ver >= threshold
        }
        
        return false
    }
    
    private func newDeviceOSVersion() -> DeviceOSVersion {
        let operatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
        return DeviceOSVersion(
            majorVersion: Int32(operatingSystemVersion.majorVersion),
            minorVersion: Int32(operatingSystemVersion.minorVersion),
            patchVersion: Int32(operatingSystemVersion.patchVersion)
        )
    }
    
    private func newJITRuntimeInfo() -> JITRuntimeInfo {
        return JITRuntimeInfo(
            hasTXMSupport: hasTXMSupport() ? 1 : 0,
            deviceOSVersion: newDeviceOSVersion()
        )
    }
    
    func childProcessDidStart(pid: Int32, processType: String) {
        guard pid > 0 else {
            return
        }
        
        guard !isJITLessModeActive, !hasHandledFailure else {
            ReportJITStatusForChild(pid, false, newJITRuntimeInfo())
            return
        }
        
        guard usePtraceJIT() || Prefs.JITSettings.isJITEnabled else {
            ReportJITStatusForChild(pid, false, newJITRuntimeInfo())
            return
        }
        
        guard shouldAttach(to: processType) else {
            ReportJITStatusForChild(pid, false, newJITRuntimeInfo())
            return
        }
        
        diagLog("tab process \(pid) started, attaching")
        attachQueue.async {
            if self.attachedPIDs.contains(pid) {
                return
            }
            self.attachedPIDs.insert(pid)
            self.schedulePreflightWatchdog(for: pid)
            let jitEnabler = self.jitEnabler
            self.attachWorkQueue.async { self.attachToProcess(pid: pid, using: jitEnabler) }
        }
    }
    
    private func attachToProcess(pid: Int32, using jitEnabler: JITEnabler, attempt: Int = 0) {
        let started = Date()
        do {
            try jitEnabler.enableJIT(forPID: pid, hasTXMSupport: hasTXMSupport())
            diagLog("attach ok pid \(pid) attempt \(attempt + 1) took \(Self.milliseconds(since: started))ms")
            attachQueue.sync {
                cancelPreflightWatchdog(for: pid)
                if attachedPIDs.contains(pid) {
                    consecutiveAttachRecoveries = 0
                    consecutiveUnexpectedEofRestarts = 0
                }
                ReportJITStatusForChild(pid, !isJITLessModeActive, newJITRuntimeInfo())
            }
        } catch {
            let nsError = error as NSError
            diagLog("attach failed pid \(pid) attempt \(attempt + 1) took \(Self.milliseconds(since: started))ms code \(nsError.code): \(nsError.localizedDescription)")
            attachQueue.sync {
                cancelPreflightWatchdog(for: pid)
                
                if attachedPIDs.contains(pid), !isJITLessModeActive, !hasHandledFailure,
                   nsError.code != Int(ESRCH),
                   attempt < firstAttachDelays.count,
                   kill(pid, 0) == 0 || errno != ESRCH {
                    retryFirstAttach(pid: pid, after: jitEnabler, attempt: attempt)
                    return
                }
                
                ReportJITStatusForChild(pid, false, newJITRuntimeInfo())
                
                guard attachedPIDs.contains(pid) else {
                    return
                }
                attachedPIDs.remove(pid)
                if nsError.code == Int(ESRCH) || (kill(pid, 0) != 0 && errno == ESRCH) {
                    diagLog("attach skipped pid \(pid): process exited")
                    return
                }
                if isInBackground {
                    diagLog("attach failed in background pid \(pid); not disabling JIT app-wide")
                    return
                }
                if Self.isTransientSocketError(nsError),
                   consecutiveAttachRecoveries + 1 < maxConsecutiveAttachRecoveries {
                    consecutiveAttachRecoveries += 1
                    diagLog("attach transient failure pid \(pid) (recovering \(consecutiveAttachRecoveries)/\(maxConsecutiveAttachRecoveries)): \(nsError.localizedDescription)")
                    restartContentProcesses(reason: "attach transient failure pid \(pid)")
                    return
                }
                handleJITFailure(error: nsError)
            }
        }
    }
    
    // Runs on attachQueue. One failure used to turn JIT off for the whole launch,
    // though a new connection usually works.
    private func retryFirstAttach(pid: Int32, after failed: JITEnabler, attempt: Int) {
        attachQueue.asyncAfter(deadline: .now() + firstAttachDelays[attempt]) {
            guard self.attachedPIDs.contains(pid), !self.isJITLessModeActive else {
                return
            }
            if self.jitEnabler === failed {
                self.replaceJITEnabler()
            }
            self.schedulePreflightWatchdog(for: pid)
            let jitEnabler = self.jitEnabler
            self.attachWorkQueue.async { self.attachToProcess(pid: pid, using: jitEnabler, attempt: attempt + 1) }
        }
    }
    
    // Runs on attachQueue.
    private func replaceJITEnabler() {
        let replacement = JITEnabler()
        replacement.usesLoopbackVPN = jitEnabler.usesLoopbackVPN
        jitEnabler = replacement
        lastReconnect = Date()
    }
    
    private static func isTransientSocketError(_ error: NSError) -> Bool {
        let text = error.localizedDescription
        return text.contains("UnexpectedEof") || text.contains("BrokenPipe") || text.contains("NotConnected")
    }
    
    private static func milliseconds(since date: Date) -> Int {
        Int(Date().timeIntervalSince(date) * 1000)
    }
    
    // Nothing tells the app when a child process ends, so look once a second.
    // Runs on watchdogQueue.
    private func watchForExit(pid: Int32, processType: String) {
        watchedPIDs[pid] = processType
        guard exitWatcher == nil else {
            return
        }
        
        let timer = DispatchSource.makeTimerSource(queue: watchdogQueue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            guard let self else {
                return
            }
            var exitedPIDs: [Int32] = []
            for (pid, type) in self.watchedPIDs where kill(pid, 0) != 0 && errno == ESRCH {
                diagLog("process \(pid) (\(type)) exited")
                self.watchedPIDs[pid] = nil
                exitedPIDs.append(pid)
            }
            if !exitedPIDs.isEmpty {
                self.attachQueue.async {
                    for pid in exitedPIDs {
                        self.cancelPreflightWatchdog(for: pid)
                        self.reattachesInFlight[pid] = nil
                        self.pendingReattachPIDs.remove(pid)
                        self.deferredReattachPIDs.remove(pid)
                        self.reattachCounts[pid] = nil
                        self.lastReattach[pid] = nil
                        self.attachedPIDs.remove(pid)
                    }
                }
            }
            if self.watchedPIDs.isEmpty {
                self.exitWatcher?.cancel()
                self.exitWatcher = nil
            }
        }
        exitWatcher = timer
        timer.resume()
    }
    
    @objc private func logApplicationState(_ notification: Notification) {
        let name = notification.name.rawValue
        attachQueue.async {
            let pids = self.attachedPIDs.sorted().map { pid in
                "\(pid)\(kill(pid, 0) != 0 && errno == ESRCH ? "(gone)" : "")"
            }
            diagLog("\(name) jitless=\(self.isJITLessModeActive) tracked pids \(pids.joined(separator: ","))")
            
            if name == UIApplication.didEnterBackgroundNotification.rawValue {
                self.isInBackground = true
                self.lastBackgroundedAt = Date()
            } else if name == UIApplication.willEnterForegroundNotification.rawValue
                        || name == UIApplication.didBecomeActiveNotification.rawValue {
                let wasBackground = self.isInBackground
                self.isInBackground = false
                if wasBackground {
                    let awayDuration = self.lastBackgroundedAt.map { Date().timeIntervalSince($0) }
                    self.lastBackgroundedAt = nil
                    self.lastForegroundAt = Date()
                    self.lastAwayDuration = awayDuration
                    self.flushDeferredReattaches(awayDuration: awayDuration)
                }
            }
        }
    }
    
    // Runs on attachQueue.
    private func flushDeferredReattaches(awayDuration: TimeInterval?) {
        guard !deferredReattachPIDs.isEmpty else {
            return
        }
        
        let pids = deferredReattachPIDs.sorted()
        deferredReattachPIDs.removeAll()
        guard !isJITLessModeActive else {
            return
        }
        
        let livePIDs = pids.filter { pid in
            attachedPIDs.contains(pid) && (kill(pid, 0) == 0 || errno != ESRCH)
        }
        guard !livePIDs.isEmpty else {
            return
        }
        
        // After a brief trip to the background, debugserver may still be releasing the
        // dropped session; give it a moment before reattaching.
        let delay: TimeInterval = (awayDuration ?? .infinity) < 60 ? 0.5 : 0
        diagLog("resuming deferred reattach in \(Int(delay * 1000))ms for pids \(livePIDs.map(String.init).joined(separator: ","))")
        
        let begin = { [weak self] in
            guard let self, !self.isJITLessModeActive, !self.isInBackground else {
                if let self, self.isInBackground {
                    self.deferredReattachPIDs.formUnion(livePIDs)
                }
                return
            }
            let stillLive = livePIDs.filter { pid in
                self.attachedPIDs.contains(pid) && (kill(pid, 0) == 0 || errno != ESRCH)
            }
            guard !stillLive.isEmpty else {
                return
            }
            // After backgrounding, the pre-background tunnel is almost always dead.
            // Start fresh once for all deferred sessions instead of hitting BrokenPipe first.
            self.replaceJITEnabler()
            for pid in stillLive {
                self.scheduleReattach(pid: pid)
            }
        }
        
        if delay > 0 {
            attachQueue.asyncAfter(deadline: .now() + delay, execute: begin)
        } else {
            begin()
        }
    }
    
    @objc private func handleDiagMessage(_ notification: Notification) {
        if let message = notification.userInfo?["message"] as? String {
            diagLog(message)
        }
    }
    
    @objc private func handleDebugSessionLost(_ notification: Notification) {
        guard let pid = (notification.userInfo?["pid"] as? NSNumber)?.int32Value else {
            return
        }
        let reason = (notification.userInfo?["reason"] as? String) ?? ""
        
        attachQueue.async {
            // Nothing to do for a process that has exited, or after JIT was turned off.
            guard !self.isJITLessModeActive,
                  self.attachedPIDs.contains(pid),
                  kill(pid, 0) == 0 || errno != ESRCH else {
                return
            }
            
            diagLog("debugger lost pid \(pid)")
            if !self.isInBackground && reason.contains("UnexpectedEof") {
                self.handleUnexpectedEof(pid: pid)
                return
            }
            self.scheduleReattach(pid: pid)
        }
    }
    
    // Runs on attachQueue.
    private func shortBackgroundDelay() -> TimeInterval {
        guard let foregroundAt = lastForegroundAt, (lastAwayDuration ?? .infinity) < 60 else {
            return 0
        }
        return max(0, 0.5 - Date().timeIntervalSince(foregroundAt))
    }
    
    // Runs on attachQueue. Device logs show reattach after UnexpectedEof stalls on
    // vAttach until timeout rather than recovering; restart tab processes right away.
    private func handleUnexpectedEof(pid: Int32) {
        guard attachedPIDs.contains(pid), !isJITLessModeActive else {
            return
        }
        if Date().timeIntervalSince(lastContentRestartAt) < 5 {
            consecutiveUnexpectedEofRestarts += 1
        } else {
            consecutiveUnexpectedEofRestarts = 1
        }
        if consecutiveUnexpectedEofRestarts >= maxConsecutiveAttachRecoveries {
            diagLog("repeated UnexpectedEof pid \(pid) (\(consecutiveUnexpectedEofRestarts)/\(maxConsecutiveAttachRecoveries)); disabling JIT")
            handleJITFailure(error: NSError(
                domain: "Reynard.JIT",
                code: Int(ECONNRESET),
                userInfo: [NSLocalizedDescriptionKey: "Debug connection kept dropping (UnexpectedEof)."]
            ))
            return
        }
        restartContentProcesses(reason: "UnexpectedEof pid \(pid) (\(consecutiveUnexpectedEofRestarts)/\(maxConsecutiveAttachRecoveries))")
    }
    
    // Runs on attachQueue.
    private func scheduleReattach(pid: Int32) {
        guard !pendingReattachPIDs.contains(pid), reattachesInFlight[pid] == nil else {
            return
        }
        
        // Don't start a new tunnel or send vAttach while iOS is suspending the app;
        // wait until returning to the foreground.
        if isInBackground {
            deferredReattachPIDs.insert(pid)
            return
        }
        
        if Date().timeIntervalSince(lastReattach[pid] ?? .distantPast) > 60 {
            reattachCounts[pid] = 0
        }
        let count = reattachCounts[pid] ?? 0
        
        // About half a minute of refusals. Stop just the stuck tab process if possible,
        // falling back to restarting all tab processes only if iOS blocks direct kill.
        guard count < 10 else {
            terminateStuckProcess(pid: pid, reason: "giving up on pid \(pid)")
            return
        }
        reattachCounts[pid] = count + 1
        pendingReattachPIDs.insert(pid)
        
        // The first attempt is immediate unless we just returned from a short trip to
        // the background (where BrokenPipe can arrive just after WillEnterForeground).
        let delay: TimeInterval = count == 0 ? shortBackgroundDelay() : 3
        attachQueue.asyncAfter(deadline: .now() + delay) {
            self.pendingReattachPIDs.remove(pid)
            guard !self.isJITLessModeActive,
                  self.attachedPIDs.contains(pid),
                  kill(pid, 0) == 0 || errno != ESRCH else {
                return
            }
            if self.isInBackground {
                self.deferredReattachPIDs.insert(pid)
                return
            }
            self.lastReattach[pid] = Date()
            
            // The connection the session used may be dead, so start from a new one.
            // Sessions lost together share it.
            if Date().timeIntervalSince(self.lastReconnect) > 5 {
                self.replaceJITEnabler()
            }
            let jitEnabler = self.jitEnabler
            let attempt = UUID()
            self.reattachesInFlight[pid] = attempt
            self.attachWorkQueue.async { self.reattach(pid: pid, attempt: attempt, using: jitEnabler) }
            self.scheduleReattachTimeout(pid: pid, attempt: attempt)
        }
    }
    
    private func reattach(pid: Int32, attempt: UUID, using jitEnabler: JITEnabler) {
        defer {
            attachQueue.async {
                if self.reattachesInFlight[pid] == attempt {
                    self.reattachesInFlight[pid] = nil
                }
            }
        }
        
        do {
            try jitEnabler.enableJIT(forPID: pid, hasTXMSupport: hasTXMSupport())
            diagLog("reattached to pid \(pid)")
            attachQueue.async {
                if self.attachedPIDs.contains(pid) {
                    self.consecutiveAttachRecoveries = 0
                    self.consecutiveUnexpectedEofRestarts = 0
                }
            }
        } catch {
            let nsError = error as NSError
            if nsError.code == Int(ESRCH) || (kill(pid, 0) != 0 && errno == ESRCH) {
                diagLog("reattach skipped pid \(pid): process exited")
                attachQueue.async {
                    self.pendingReattachPIDs.remove(pid)
                    self.deferredReattachPIDs.remove(pid)
                    self.reattachCounts[pid] = nil
                    self.lastReattach[pid] = nil
                    self.attachedPIDs.remove(pid)
                }
                return
            }
            diagLog("reattach failed pid \(pid): \(error.localizedDescription)")
            attachQueue.async {
                if !self.isInBackground && nsError.localizedDescription.contains("UnexpectedEof") {
                    self.handleUnexpectedEof(pid: pid)
                    return
                }
                self.scheduleReattach(pid: pid)
            }
        }
    }
    
    // Runs on attachQueue. Kills only the stuck process when possible so newly
    // launched healthy tabs aren't dragged down with it.
    private func terminateStuckProcess(pid: Int32, reason: String) {
        let forgetPID = {
            self.reattachesInFlight[pid] = nil
            self.pendingReattachPIDs.remove(pid)
            self.deferredReattachPIDs.remove(pid)
            self.reattachCounts[pid] = nil
            self.lastReattach[pid] = nil
            self.attachedPIDs.remove(pid)
        }
        
        if kill(pid, 0) != 0 && errno == ESRCH {
            diagLog("\(reason), pid already exited")
            forgetPID()
            return
        }
        
        if kill(pid, SIGKILL) == 0 {
            diagLog("\(reason), killed pid \(pid) only")
            forgetPID()
            return
        }
        
        if errno == ESRCH {
            diagLog("\(reason), pid already exited")
            forgetPID()
            return
        }
        
        restartContentProcesses(reason: "\(reason), kill(\(pid)) failed errno \(errno)")
    }
    
    // Runs on attachQueue.
    private func restartContentProcesses(reason: String) {
        diagLog("\(reason), restarting tab processes")
        lastContentRestartAt = Date()
        cancelAllPreflightWatchdogs()
        reattachesInFlight.removeAll()
        pendingReattachPIDs.removeAll()
        deferredReattachPIDs.removeAll()
        reattachCounts.removeAll()
        lastReattach.removeAll()
        attachedPIDs.removeAll()
        jitEnabler.detachAllJITSessions()
        replaceJITEnabler()
        KillContentProcesses()
    }
    
    // Attaching has no timeout of its own: debugserver can leave vAttach unanswered
    // for minutes, with the tab stuck the whole time. Successful reattaches in device
    // logs take 1.2–2.0s, so 4s cuts black-screen stalls in half with 2x headroom.
    private func scheduleReattachTimeout(pid: Int32, attempt: UUID) {
        afterForegroundRunning(
            seconds: 4,
            on: attachQueue,
            isCancelled: { [weak self] in
                guard let self else { return true }
                return self.reattachesInFlight[pid] != attempt
                    || !self.attachedPIDs.contains(pid)
                    || self.isJITLessModeActive
            },
            execute: { [weak self] in
                guard let self else { return }
                self.terminateStuckProcess(pid: pid, reason: "reattach timed out pid \(pid)")
            }
        )
    }
    
    private func schedulePreflightWatchdog(for pid: Int32) {
        var watchdog: DispatchWorkItem?
        watchdog = DispatchWorkItem { [weak self] in
            guard let self,
                  let watchdog,
                  !watchdog.isCancelled,
                  self.preflightWatchdogs[pid] === watchdog,
                  !self.isJITLessModeActive,
                  self.attachedPIDs.contains(pid) else {
                return
            }
            
            self.preflightWatchdogs.removeValue(forKey: pid)
            self.attachedPIDs.remove(pid)
            ReportJITStatusForChild(pid, false, self.newJITRuntimeInfo())
            guard !self.isInBackground else {
                diagLog("attach timed out in background pid \(pid); ignoring")
                return
            }
            self.consecutiveAttachRecoveries += 1
            if self.consecutiveAttachRecoveries < self.maxConsecutiveAttachRecoveries {
                diagLog("attach timed out pid \(pid) (recovering \(self.consecutiveAttachRecoveries)/\(self.maxConsecutiveAttachRecoveries))")
                self.restartContentProcesses(reason: "attach timed out pid \(pid)")
                return
            }
            diagLog("attach timed out pid \(pid) (\(self.consecutiveAttachRecoveries)/\(self.maxConsecutiveAttachRecoveries)); disabling JIT")
            self.handleJITFailure(error: NSError(domain: "Reynard.JIT", code: Int(ETIMEDOUT), userInfo: nil))
        }
        
        guard let watchdog else {
            return
        }
        
        preflightWatchdogs[pid] = watchdog
        afterForegroundRunning(
            seconds: preflightTimeoutSeconds,
            on: attachQueue,
            isCancelled: { [weak self] in
                guard let self else { return true }
                return watchdog.isCancelled || self.preflightWatchdogs[pid] !== watchdog
            },
            execute: {
                watchdog.perform()
            }
        )
    }
    
    // Counts only seconds the app spends running in the foreground, and stops
    // polling as soon as the attempt finishes. A plain deadline also counts
    // suspension, which timed out attaches right on return from background.
    private func afterForegroundRunning(
        seconds: Int,
        on queue: DispatchQueue,
        isCancelled: @escaping () -> Bool,
        execute work: @escaping () -> Void
    ) {
        guard !isCancelled() else {
            return
        }
        guard seconds > 0 else {
            work()
            return
        }
        
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, !isCancelled() else {
                return
            }
            let remaining = self.isInBackground ? seconds : seconds - 1
            self.afterForegroundRunning(seconds: remaining, on: queue, isCancelled: isCancelled, execute: work)
        }
    }
    
    private func cancelPreflightWatchdog(for pid: Int32) {
        preflightWatchdogs[pid]?.cancel()
        preflightWatchdogs.removeValue(forKey: pid)
    }
    
    private func cancelAllPreflightWatchdogs() {
        for pid in preflightWatchdogs.keys {
            cancelPreflightWatchdog(for: pid)
        }
    }
    
    private func handleJITFailure(error: NSError) {
        activateJITLessMode()
        DispatchQueue.main.async {
            guard !self.hasHandledFailure else {
                return
            }
            self.hasHandledFailure = true
            self.presentEnablementFailureScreen(
                error: error,
                showsErrorDetails: error.code != Int(ETIMEDOUT)
            )
        }
    }
    
    private func presentEnablementFailureScreen(error: NSError, showsErrorDetails: Bool, retryCount: Int = 0) {
        guard retryCount <= failurePresentationRetryLimit else {
            return
        }
        
        guard Self.canPresentFailureUI() else {
            pendingFailureAction = { [weak self] in
                self?.presentEnablementFailureScreen(error: error, showsErrorDetails: showsErrorDetails)
            }
            return
        }
        
        guard let presenter = UIApplication.shared.topViewController() else {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) {
                self.presentEnablementFailureScreen(error: error, showsErrorDetails: showsErrorDetails, retryCount: retryCount + 1)
            }
            return
        }
        
        let description = error.localizedDescription.isEmpty ? NSLocalizedString("Unknown error.", comment: "") : error.localizedDescription
        let messageText: String
        if usePtraceJIT() {
            messageText = NSLocalizedString("It's extremely rare that you encounter this issue! Make sure that your TrollStore installation or jailbroken environment is properly configured.\n\nYou may use the browser without JIT temporarily until the next launch by activating JIT-Less Mode.", comment: "Paragraph break intentional")
        } else if Prefs.DeveloperSettings.jitWithLoopbackVPNEnabled {
            messageText = NSLocalizedString("Please check that your pairing file is valid, your loopback VPN is on, and you're connected to a stable Wi-Fi network.\n\nYou may use the browser without JIT temporarily until the next launch by activating JIT-Less Mode.", comment: "Paragraph break intentional")
        } else {
            messageText = NSLocalizedString("Please check that your pairing file is valid. If it wasn't generated with iloader, it might no longer work with Reynard. Generate a new one with iloader, import it in Settings, then enable JIT again.\n\nYou may use the browser without JIT temporarily until the next launch by activating JIT-Less Mode.", comment: "Paragraph break intentional")
        }
        
        let viewController = JITFailureViewController(
            errorCode: error.code,
            errorDescription: description,
            showsErrorDetails: showsErrorDetails,
            titleText: NSLocalizedString("Failed to enable JIT", comment: ""),
            messageText: messageText,
            actionButtonTitle: NSLocalizedString("Activate JIT-Less Mode", comment: "")
        )
        viewController.modalPresentationStyle = .pageSheet
        viewController.modalTransitionStyle = .coverVertical
        presenter.present(viewController, animated: true)
    }
    
    private func presentMissingDDIFailureScreen(retryCount: Int = 0) {
        guard retryCount <= failurePresentationRetryLimit else {
            return
        }
        
        guard Self.canPresentFailureUI() else {
            pendingFailureAction = { [weak self] in
                self?.presentMissingDDIFailureScreen()
            }
            return
        }
        
        guard let presenter = UIApplication.shared.topViewController() else {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) {
                self.presentMissingDDIFailureScreen(retryCount: retryCount + 1)
            }
            return
        }
        
        let viewController = JITFailureViewController(
            errorCode: Int(ENOENT),
            errorDescription: NSLocalizedString("Required DDI files are missing.", comment: ""),
            showsErrorDetails: false,
            titleText: NSLocalizedString("Failed to enable JIT", comment: ""),
            messageText: NSLocalizedString("The required Developer Disk Image files for enabling JIT were not found.\n\nJIT has been disabled. Quit the app using the button below, then re-enable JIT from the browser settings.", comment: "Paragraph break intentional"),
            actionButtonTitle: NSLocalizedString("Quit Reynard", comment: ""),
            onPrimaryAction: {
                self.disableJITAndQuit()
            }
        )
        viewController.modalPresentationStyle = .pageSheet
        viewController.modalTransitionStyle = .coverVertical
        presenter.present(viewController, animated: true)
    }
    
    private func disableJITAndQuit() {
        Prefs.JITSettings.isJITEnabled = false
        quitApp()
    }
    
    private func quitApp() {
        UIApplication.shared.perform(#selector(NSXPCConnection.suspend))
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(1)) {
            exit(EXIT_SUCCESS)
        }
    }
    
    private func activateJITLessMode() {
        guard !isJITLessModeActive else {
            return
        }
        
        isJITLessModeActive = true
        if hasTXMSupport() {
            KillContentProcesses()
        }
        
        attachQueue.async {
            self.cancelAllPreflightWatchdogs()
            self.attachedPIDs.removeAll()
            self.jitEnabler.detachAllJITSessions()
        }
        
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .jitlessModeDidActivate, object: nil)
        }
    }
    
    private static func canPresentFailureUI() -> Bool {
        guard UIApplication.shared.applicationState == .active else {
            return false
        }
        
        return UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .contains { $0.activationState == .foregroundActive }
    }
    
    @objc private func handleApplicationDidBecomeActive() {
        let action = pendingFailureAction
        pendingFailureAction = nil
        action?()
    }
    
    @objc private func handleChildProcessNotification(_ notification: Notification) {
        guard
            let userInfo = notification.userInfo,
            let pidNumber = userInfo["pid"] as? NSNumber,
            let processType = userInfo["processType"] as? String
        else {
            return
        }
        
        let pid = pidNumber.int32Value
        // Sent once the child has answered the bootstrap message.
        diagLog("process \(pid) (\(processType)) ready")
        watchdogQueue.async { self.watchForExit(pid: pid, processType: processType) }
        childProcessDidStart(pid: pid, processType: processType)
    }
}
