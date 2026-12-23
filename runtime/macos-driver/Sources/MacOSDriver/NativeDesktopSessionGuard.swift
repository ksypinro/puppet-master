import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

struct NativeDesktopSessionSample: Equatable, Sendable {
    let accessibility: Bool
    let onConsole: Bool
    let loginDone: Bool
    let locked: Bool?
    var blockers: [String] {
        var result: [String] = []
        if !accessibility { result.append("accessibility_not_trusted") }
        if !onConsole { result.append("session_not_on_console") }
        if !loginDone { result.append("session_login_incomplete") }
        if locked == nil { result.append("lock_state_unavailable") }
        else if locked == true { result.append("session_locked") }
        return result
    }
    var ready: Bool { blockers.isEmpty }
    var diagnostic: NativeDesktopSessionDiagnostic {
        .init(ready: ready, blockers: blockers)
    }
    static func current() -> Self {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        return .init(accessibility: AXIsProcessTrusted(),
            onConsole: session[kCGSessionOnConsoleKey as String] as? Bool ?? false,
            loginDone: session[kCGSessionLoginDoneKey as String] as? Bool ?? false,
            locked: session["CGSSessionScreenIsLocked"] as? Bool)
    }
}

/// Worker-local conservative lifecycle authority. Notifications latch a gap even
/// when the session is ready again before the next request. It never grants TCC.
struct NativeDesktopSessionDiagnostic: Encodable {
    let ready: Bool
    let blockers: [String]
}

final class NativeDesktopSessionGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var revision: UInt64 = 0
    private var previous: NativeDesktopSessionSample?
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    private let sample: () -> NativeDesktopSessionSample
    init(sample: @escaping () -> NativeDesktopSessionSample, notifications: Bool = false) {
        self.sample = sample
        if notifications {
            let workspace = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification,
                         NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification] {
                tokens.append((workspace, workspace.addObserver(forName:name,object:nil,queue:nil) { [weak self] _ in self?.recordGap() }))
            }
            let distributed = DistributedNotificationCenter.default()
            for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
                tokens.append((distributed, distributed.addObserver(forName:Notification.Name(name),object:nil,queue:nil) { [weak self] _ in self?.recordGap() }))
            }
        }
    }
    deinit { for (center, token) in tokens { center.removeObserver(token) } }
    func recordGap() { lock.lock(); revision &+= 1; lock.unlock() }
    func checkpoint() -> (ready: Bool, revision: UInt64, blockers: [String]) {
        let current = sample()
        lock.lock(); defer { lock.unlock() }
        if let previous, previous != current { revision &+= 1 }
        previous = current
        return (current.ready, revision, current.blockers)
    }
}
