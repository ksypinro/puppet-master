import AppKit
import ApplicationServices
import Foundation

// Read-only independent oracle for an explicitly owned TextEdit PID. No setters,
// event posting, AppleEvents, permission prompts or filesystem document writes.
let inventoryOnly = CommandLine.arguments.count == 3 && CommandLine.arguments[2] == "--inventory-only"
guard (CommandLine.arguments.count == 2 || inventoryOnly), let pid = Int32(CommandLine.arguments[1]), pid > 0,
      let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier == "com.apple.TextEdit",
      app.bundleURL?.standardizedFileURL.path == "/System/Applications/TextEdit.app",
      AXIsProcessTrusted() else { exit(2) }
let application = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(application, 0.25)
let deadline = ProcessInfo.processInfo.systemUptime + 4
var remaining = 1500
var complete = true
@MainActor func read(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    guard remaining > 0, ProcessInfo.processInfo.systemUptime < deadline else { return nil }
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}
@MainActor func string(_ element: AXUIElement, _ name: String) -> String? { read(element,name) as? String }
@MainActor func scan(_ element: AXUIElement, depth: Int, records: inout [[String: Any]]) {
    guard remaining > 0, depth <= 24, ProcessInfo.processInfo.systemUptime < deadline else { complete = false; return }
    remaining -= 1
    let role = string(element,"AXRole") ?? ""
    if role.isEmpty { complete = false }
    var record: [String:Any] = ["role":role]
    for name in ["AXTitle","AXIdentifier"] { if let value=string(element,name) { record[name]=value } }
    if role == "AXTextArea", string(element,"AXIdentifier") == "First Text View",
       let count = read(element,"AXNumberOfCharacters") as? Int { record["character_count"]=count }
    if !inventoryOnly, role == "AXTextArea", string(element,"AXIdentifier") == "First Text View",
       string(element,"AXSubrole") != "AXSecureTextField",
       (read(element,"AXProtectedContent") as? Bool) != true, let value=string(element,"AXValue"), value.utf8.count <= 102400 {
        record["AXValue"]=value
    }
    records.append(record)
    var count: CFIndex = 0
    let status = AXUIElementGetAttributeValueCount(element, "AXChildren" as CFString, &count)
    if status == .attributeUnsupported || status == .noValue { return }
    guard status == .success, count >= 0, count <= remaining else { complete=false; return }
    if count == 0 { return }
    guard let children=read(element,"AXChildren") as? [AXUIElement], children.count==count else { complete=false; return }
    for child in children { scan(child,depth:depth+1,records:&records) }
}
guard let windows = read(application,"AXWindows") as? [AXUIElement], windows.count <= 32 else { exit(3) }
let focusedWindow=read(application,"AXFocusedWindow")
var output: [[String:Any]]=[]
for window in windows {
    guard let title=string(window,"AXTitle") else { exit(3) }
    var tree: [[String:Any]]=[];scan(window,depth:0,records:&tree)
    var entry: [String:Any] = ["title":title,"nodes":tree,"focused":focusedWindow.map { CFEqual($0,window) } ?? false]
    if let document=read(window,"AXDocument") {
        if let url=document as? URL { entry["document"]=url.absoluteString }
        else if let value=document as? String { entry["document"]=value }
    }
    if let edited=read(window,"AXEdited") as? Bool { entry["edited"]=edited }
    output.append(entry)
}
var menus: [[String:Any]]=[]
if let menu = read(application,"AXMenuBar"), CFGetTypeID(menu) == AXUIElementGetTypeID() {
    scan(menu as! AXUIElement,depth:0,records:&menus)
}
guard remaining > 0, ProcessInfo.processInfo.systemUptime < deadline else { exit(4) }
let result: [String:Any] = ["schema":"macos.driver.textedit_oracle","pid":pid,
    "launch_time":app.launchDate?.timeIntervalSince1970 ?? 0,"complete":complete,"inventory_only":inventoryOnly,"windows":output,"menu_nodes":menus]
let data=try JSONSerialization.data(withJSONObject:result,options:[.sortedKeys])
FileHandle.standardOutput.write(data+Data([10]))
