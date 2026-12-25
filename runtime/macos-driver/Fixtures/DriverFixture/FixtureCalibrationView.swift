import AppKit
import CoreGraphics
import SwiftUI

/// Hardware calibration is independent app-local geometry and real NSEvent evidence.
/// Commands move only this owned window; display settings never change.
struct FixtureCalibrationView: View {
    @State private var instance = UUID().uuidString.lowercased()
    var body: some View {
        VStack {
            Text("Owned calibration").accessibilityIdentifier("fixture.instance." + instance)
            CalibrationSurface(instance: instance).frame(width: 420, height: 360)
        }.padding(16).background(FixtureWindowIdentity(instanceID: instance).frame(width: 0, height: 0))
    }
}
private struct CalibrationSurface: NSViewRepresentable {
    let instance: String
    func makeNSView(context: Context) -> CalibrationBoard { CalibrationBoard(instance: instance) }
    func updateNSView(_ view: CalibrationBoard, context: Context) {}
}
private final class CalibrationPad: NSView {
    weak var board: CalibrationBoard?
    var name = ""
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func isAccessibilityEnabled() -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemBlue.setFill(); bounds.fill()
        (name as NSString).draw(at: CGPoint(x: 3, y: 3), withAttributes: [.foregroundColor:NSColor.white])
    }
    override func mouseDown(with event: NSEvent) { record(event, "down") }
    override func mouseUp(with event: NSEvent) { record(event, "up") }
    private func record(_ event: NSEvent, _ phase: String) {
        guard let board, let cg = event.cgEvent else { return }
        let local=convert(event.locationInWindow,from:nil)
        board.record("calibration_hit", ["target":name,"phase":phase,"desktop":[cg.location.x,cg.location.y],
            "local":[local.x,local.y],"click_count":event.clickCount,"epoch":board.epoch])
    }
}
private final class CalibrationBoard: NSView {
    let instance: String
    var pads: [CalibrationPad]=[]
    var timer: Timer?
    var displayIndex = -1
    var epoch = 0
    init(instance: String) {
        self.instance=instance;super.init(frame:.zero)
        for y in 0..<3 { for x in 0..<3 {
            let pad=CalibrationPad(frame:NSRect(x:20+x*130,y:70+y*95,width:60,height:60))
            pad.name="grid-\(y)-\(x)";pad.board=self;pad.setAccessibilityIdentifier("fixture.calibration."+pad.name)
            pads.append(pad);addSubview(pad)
        }}
        let clip=NSClipView(frame:NSRect(x:20,y:10,width:60,height:40))
        clip.setAccessibilityElement(true);clip.setAccessibilityRole(.group);clip.setAccessibilityIdentifier("fixture.calibration.clip")
        let pad=CalibrationPad(frame:NSRect(x:0,y:0,width:120,height:40))
        pad.name="clipped";pad.board=self;pad.setAccessibilityIdentifier("fixture.calibration.clipped")
        clip.documentView=pad;pads.append(pad);addSubview(clip)
        FixtureOracle.shared.record(instanceID:instance,controlID:"fixture.calibration",operation:"instance",value:instance)
    }
    required init?(coder: NSCoder) { fatalError("unavailable") }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow();timer?.invalidate();timer=nil
        guard window != nil else { return }
        let task=Timer(timeInterval:0.025,repeats:true) { [weak self] _ in MainActor.assumeIsolated { self?.command() } }
        timer=task;RunLoop.main.add(task,forMode:.common)
    }
    func record(_ operation: String, _ value: [String:Any]) {
        guard let data=try? JSONSerialization.data(withJSONObject:value,options:[.sortedKeys]),let text=String(data:data,encoding:.utf8) else { return }
        FixtureOracle.shared.record(instanceID:instance,controlID:"fixture.calibration",operation:operation,value:text)
    }
    func rect(_ frame: CGRect) -> [Double] { [frame.minX,frame.minY,frame.width,frame.height] }
    func desktop(_ view: NSView, _ rect: CGRect) -> CGRect {
        guard let window else { return .zero }
        let r=window.convertToScreen(view.convert(rect,to:nil))
        let top=CGDisplayBounds(CGMainDisplayID()).height
        return CGRect(x:r.minX,y:top-r.maxY,width:r.width,height:r.height)
    }
    func snapshot(_ command: String) {
        guard let window else { return }
        let screens=NSScreen.screens.sorted { screenID($0)<screenID($1) }
        let displays: [[String:Any]]=screens.map { screen in
            let id=screenID(screen);let mode=CGDisplayCopyDisplayMode(id)
            return ["id":id,"bounds":rect(CGDisplayBounds(id)),"visible_cocoa":rect(screen.visibleFrame),
                "scale":screen.backingScaleFactor,"rotation":CGDisplayRotation(id),
                "pixel_width":mode?.pixelWidth ?? 0,"pixel_height":mode?.pixelHeight ?? 0,
                "mirrored":CGDisplayIsInMirrorSet(id) != 0]
        }
        let targets: [[String:Any]]=pads.map { ["id":$0.name,"frame":rect(desktop($0,$0.bounds)),
            "visible":rect(desktop($0,$0.visibleRect)),"local_size":[$0.bounds.width,$0.bounds.height]] }
        var active=[CGDirectDisplayID](repeating:0,count:16);var count:UInt32=0
        guard CGGetActiveDisplayList(16,&active,&count) == .success, count>0,count<16 else { return }
        record("calibration_snapshot",["active_display_ids":Array(active.prefix(Int(count))).sorted(),"command_id":command,"epoch":epoch,"displays":displays,
            "display_id":window.screen.map { screenID($0) } ?? 0,"targets":targets,"window_number":window.windowNumber])
    }
    func screenID(_ screen: NSScreen) -> CGDirectDisplayID { (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0 }
    func command() {
        guard let c=FixtureFaultController.shared.nextCommand(instanceID:instance),let window else { return }
        switch c["kind"] {
        case "calibration_next":
            let screens=NSScreen.screens.sorted { screenID($0)<screenID($1) }
            displayIndex += 1
            guard screens.indices.contains(displayIndex) else { return }
            let frame=screens[displayIndex].visibleFrame
            guard frame.width>window.frame.width+40,frame.height>window.frame.height+40 else { return }
            window.setFrameOrigin(CGPoint(x:frame.midX-window.frame.width/2,y:frame.midY-window.frame.height/2));epoch += 1
            window.makeKeyAndOrderFront(nil)
        case "calibration_shift": window.setFrameOrigin(CGPoint(x:window.frame.minX+12,y:window.frame.minY+12));epoch += 1
        case "calibration_snapshot": break
        default: return
        }
        window.contentView?.layoutSubtreeIfNeeded();snapshot(c["id"] ?? "")
    }
}
