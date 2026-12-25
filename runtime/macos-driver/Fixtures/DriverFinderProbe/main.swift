import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

// Independent read-only Finder inventory. Only explicitly owned window IDs get
// a bounded AX tree; existing user windows expose metadata only. No setters/events.
guard CommandLine.arguments.count >= 2, let pid = Int32(CommandLine.arguments[1]), pid > 0,
      let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier == "com.apple.finder",
      app.bundleURL?.standardizedFileURL.path == "/System/Library/CoreServices/Finder.app",
      AXIsProcessTrusted() else { exit(2) }
let owned = Set(CommandLine.arguments.dropFirst(2).compactMap { UInt32($0) })
guard owned.count == CommandLine.arguments.count - 2 else { exit(2) }
let application = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(application, 0.25)
let deadline = ProcessInfo.processInfo.systemUptime + 4
var remaining = 1500
var complete = true
@MainActor func read(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    guard remaining > 0, ProcessInfo.processInfo.systemUptime < deadline else { complete=false; return nil }
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}
@MainActor func text(_ element: AXUIElement, _ name: String) -> String? { read(element,name) as? String }
@MainActor func scan(_ element: AXUIElement, depth: Int, records: inout [[String:Any]]) {
    guard remaining > 0, depth <= 24, ProcessInfo.processInfo.systemUptime < deadline else { complete=false; return }
    remaining -= 1
    guard let role=text(element,"AXRole") else { complete=false; return }
    var record: [String:Any] = ["role":role]
    for name in ["AXTitle","AXIdentifier","AXDescription","AXSubrole"] { if let value=text(element,name) { record[name]=value } }
    if role == "AXStaticText", let value=text(element,"AXValue"), value.utf8.count <= 8192 { record["AXValue"]=value }
    records.append(record)
    var count: CFIndex = 0
    let status=AXUIElementGetAttributeValueCount(element,"AXChildren" as CFString,&count)
    if status == .attributeUnsupported || status == .noValue { return }
    guard status == .success, count >= 0, count <= remaining else { complete=false; return }
    if count == 0 { return }
    guard let children=read(element,"AXChildren") as? [AXUIElement], children.count==count else { complete=false; return }
    for child in children { scan(child,depth:depth+1,records:&records) }
}
let cg = (CGWindowListCopyWindowInfo(.optionAll,kCGNullWindowID) as? [[String:Any]] ?? []).filter {
    ($0[kCGWindowOwnerPID as String] as? Int32)==pid && ($0[kCGWindowLayer as String] as? Int)==0
}
guard let windows=read(application,"AXWindows") as? [AXUIElement], windows.count <= 64 else { exit(3) }
let focused=read(application,"AXFocusedWindow")
var output: [[String:Any]]=[]
var ids=Set<UInt32>()
for window in windows {
    guard let title=text(window,"AXTitle"), let pos=read(window,"AXPosition"), let size=read(window,"AXSize"),
          CFGetTypeID(pos)==AXValueGetTypeID(), CFGetTypeID(size)==AXValueGetTypeID() else { exit(3) }
    var point=CGPoint.zero; var extent=CGSize.zero
    guard AXValueGetValue(pos as! AXValue,.cgPoint,&point), AXValueGetValue(size as! AXValue,.cgSize,&extent) else { exit(3) }
    let bounds=CGRect(origin:point,size:extent)
    let matches=cg.filter {
        guard let raw=$0[kCGWindowBounds as String] as? [String:Any], let rect=CGRect(dictionaryRepresentation:raw as CFDictionary) else { return false }
        return abs(rect.minX-bounds.minX)<0.5 && abs(rect.minY-bounds.minY)<0.5 &&
               abs(rect.width-bounds.width)<0.5 && abs(rect.height-bounds.height)<0.5
    }
    guard matches.count==1, let id=matches[0][kCGWindowNumber as String] as? UInt32, ids.insert(id).inserted else { exit(3) }
    var entry: [String:Any] = ["id":id,"title":title,"focused":focused.map { CFEqual($0,window) } ?? false,
        "bounds":[point.x,point.y,extent.width,extent.height]]
    if let doc=read(window,"AXDocument") {
        if let url=doc as? URL { entry["document"]=url.absoluteString }
        else if let value=doc as? String { entry["document"]=value }
    }
    if owned.contains(id) { var nodes: [[String:Any]]=[];scan(window,depth:0,records:&nodes);entry["nodes"]=nodes }
    output.append(entry)
}
guard ProcessInfo.processInfo.systemUptime < deadline, remaining > 0 else { exit(4) }
let result: [String:Any] = ["schema":"macos.driver.finder_oracle","pid":pid,
    "launch_time":app.launchDate?.timeIntervalSince1970 ?? 0,"complete":complete,"windows":output]
let data=try JSONSerialization.data(withJSONObject:result,options:[.sortedKeys])
FileHandle.standardOutput.write(data+Data([10]))
