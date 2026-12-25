import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import Security

// Independent system-state witness. No permission prompts, input, session control,
// private user content, or writes except the caller's stdout evidence stream.
let args=CommandLine.arguments
let watching=args.count==3 && args[1]=="--watch"
guard args.count==1 || watching else { exit(2) }
let stop=watching ? URL(fileURLWithPath:args[2]) : nil
@MainActor enum Recorder {
static let instance=UUID().uuidString.lowercased()
static var sequence=0
static func emit(_ event: String) {
    let s=CGSessionCopyCurrentDictionary() as? [String:Any] ?? [:]
    var session: SecuritySessionId=0
    var flags: SessionAttributeBits=[]
    let status=SessionGetInfo(callerSecuritySession,&session,&flags)
    sequence += 1
    let record: [String:Any] = ["schema":"macos.driver.session_probe","instance":instance,"sequence":sequence,
        "event":event,"time":Date().timeIntervalSince1970,"uptime":ProcessInfo.processInfo.systemUptime,
        "uid":getuid(),"security_session":status == errSecSuccess ? Int(session) : -1,
        "on_console":s[kCGSessionOnConsoleKey as String] as? Bool ?? false,
        "login_done":s[kCGSessionLoginDoneKey as String] as? Bool ?? false,
        "locked":s["CGSSessionScreenIsLocked"] as? Bool as Any? ?? NSNull(),
        "probe_ax_trusted":AXIsProcessTrusted()]
    if let data=try? JSONSerialization.data(withJSONObject:record,options:[.sortedKeys]) {
        FileHandle.standardOutput.write(data+Data([10]));try? FileHandle.standardOutput.synchronize()
    }
}
}
Recorder.emit("start")
if watching {
    var observers: [(NotificationCenter,NSObjectProtocol)]=[]
    let center=NSWorkspace.shared.notificationCenter
    for (name,label) in [(NSWorkspace.sessionDidResignActiveNotification,"session_inactive"),
                         (NSWorkspace.sessionDidBecomeActiveNotification,"session_active"),
                         (NSWorkspace.willSleepNotification,"will_sleep"),(NSWorkspace.didWakeNotification,"did_wake"),
                         (NSWorkspace.willPowerOffNotification,"will_logout_or_poweroff")] {
        observers.append((center,center.addObserver(forName:name,object:nil,queue:.main) { _ in MainActor.assumeIsolated { Recorder.emit(label) } }))
    }
    let distributed=DistributedNotificationCenter.default()
    for (name,label) in [("com.apple.screenIsLocked","locked"),("com.apple.screenIsUnlocked","unlocked")] {
        observers.append((distributed,distributed.addObserver(forName:Notification.Name(name),object:nil,queue:.main) { _ in MainActor.assumeIsolated { Recorder.emit(label) } }))
    }
    let deadline=Date().addingTimeInterval(3600)
    while Date()<deadline && !FileManager.default.fileExists(atPath:stop!.path) {
        RunLoop.current.run(until:Date().addingTimeInterval(0.25));Recorder.emit("sample")
    }
    Recorder.emit(Date()>=deadline ? "expired" : "stopped")
    for (center,token) in observers { center.removeObserver(token) }
}
