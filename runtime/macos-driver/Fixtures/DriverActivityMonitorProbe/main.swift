import AppKit
import ApplicationServices
import Foundation

// Read-only bounded capture of the real system app; no AX actions, setters or prompts.
guard CommandLine.arguments.count == 2, let pid = Int32(CommandLine.arguments[1]), pid > 0,
      let app = NSRunningApplication(processIdentifier:pid), app.bundleIdentifier == "com.apple.ActivityMonitor",
      app.bundleURL?.standardizedFileURL.path == "/System/Applications/Utilities/Activity Monitor.app", AXIsProcessTrusted() else { exit(2) }
let deadline = ProcessInfo.processInfo.systemUptime + 5
var records: [[String: Any]] = []
var complete = true
let root = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(root,0.2)
@MainActor func read(_ element: AXUIElement,_ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element,name as CFString,&value) == .success ? value : nil
}
@MainActor func scan(_ element: AXUIElement, parent: Int?, depth: Int) {
    guard depth <= 24, records.count < 4000, ProcessInfo.processInfo.systemUptime < deadline else { complete=false; return }
    let token=records.count
    guard let role=read(element,"AXRole") as? String, role != "AXSecureTextField" else { complete=false; return }
    var node: [String:Any] = ["token":token,"role":role,"parent":parent as Any? ?? NSNull()]
    for key in ["AXTitle","AXDescription","AXValue","AXSelected","AXMenuItemMarkChar","AXSubrole"] {
        if let value=read(element,key) {
            if let text=value as? String { if text.utf8.count <= 4096 { node[key]=text } else { complete=false } }
            else if let number=value as? NSNumber { node[key]=number }
        }
    }
    records.append(node)
    var count: CFIndex=0
    let status=AXUIElementGetAttributeValueCount(element,"AXChildren" as CFString,&count)
    if status == .attributeUnsupported || status == .noValue { return }
    guard status == .success, count >= 0, count <= 4000-records.count else { complete=false; return }
    if count == 0 { return }
    guard let children=read(element,"AXChildren") as? [AXUIElement], children.count==count else { complete=false; return }
    for child in children { scan(child,parent:token,depth:depth+1) }
}
let start=DispatchTime.now().uptimeNanoseconds
scan(root,parent:nil,depth:0)
let output: [String:Any] = ["schema":"macos.driver.activity_monitor_probe","pid":pid,
    "bundle_id":"com.apple.ActivityMonitor","launch_time":app.launchDate?.timeIntervalSince1970 as Any? ?? NSNull(),
    "complete":complete,"started_ns":String(start),"finished_ns":String(DispatchTime.now().uptimeNanoseconds),"nodes":records]
let data=try JSONSerialization.data(withJSONObject:output,options:[.sortedKeys])
FileHandle.standardOutput.write(data+Data([10]))
