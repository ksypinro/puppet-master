import ApplicationServices
import Foundation
import XCTest
@testable import MacOSDriver

final class NativeDocumentEditorTests: XCTestCase {
    private func fixture(bundle: String = "com.apple.TextEdit", path: String = "/System/Applications/TextEdit.app") throws -> NativeSemanticFixture {
        let shim = SemanticActionShim(); shim.role = "AXTextArea"; shim.subrole = nil
        for name in ["AXEnabled", "AXEditable", "AXProtectedContent"] { shim.attributeOverrides[name] = (.attributeUnsupported,nil) }
        shim.attributeOverrides["AXIdentifier"] = (.success,.cf("First Text View" as CFString))
        return try NativeSemanticFixture(shim,process:.init(bundleID:bundle,pid:44,processStartIdentity:"start",executableIdentity:path))
    }
    private let text: [String:Any] = ["text":["mode":"replace","mechanism":"accessibility_value","expected_current":"old","text":"Unicode 😀 e\u{301}\nالعربية"]]

    func testSystemTextEditDocumentCanReadReplaceAndSelectWithoutInventedEnabledAttribute() throws {
        let f=try fixture()
        let context=try NativeAXReadOnlyService.context(timeoutNanoseconds:1_000_000_000,cancellation:nil)
        XCTAssertTrue(f.backend.isDocumentEditor(f.shim.target,context:context))
        if case .value = f.backend.copyAttribute("AXEnabled",from:f.shim.target,context:context) { XCTFail("must retain unsupported AXEnabled") }
        XCTAssertEqual(try f.execute("replace",fields:text,timeoutMS:1000).verification,.verified)
        XCTAssertEqual(try f.execute("select_range",fields:["range_start":0,"range_length":2],timeoutMS:1000).verification,.verified)
    }
    func testSpoofedBundlePathIdentifierAndRoleCannotEnableException() throws {
        for mode in 0..<4 {
            let f=try fixture(bundle:mode==0 ? "other.app":"com.apple.TextEdit",path:mode==1 ? "/tmp/TextEdit.app":"/System/Applications/TextEdit.app")
            if mode==2 { f.shim.attributeOverrides["AXIdentifier"] = (.success,.cf("dialog" as CFString)) }
            if mode==3 { f.shim.role="AXTextField" }
            XCTAssertEqual(try f.execute("replace",fields:text,timeoutMS:1000).dispatch,.notDispatched)
            XCTAssertTrue(f.shim.writes.isEmpty)
        }
    }
    func testSecureDisabledReadOnlyProtectedAndFailedReadsRefuse() throws {
        for mode in 0..<7 {
            let f=try fixture()
            switch mode {
            case 0:f.shim.subrole="AXSecureTextField"
            case 1:f.shim.attributeOverrides["AXEnabled"] = (.success,.cf(kCFBooleanFalse))
            case 2:f.shim.attributeOverrides["AXEditable"] = (.success,.cf(kCFBooleanFalse))
            case 3:f.shim.attributeOverrides["AXProtectedContent"] = (.success,.cf(kCFBooleanTrue))
            case 4:f.shim.writable=false
            case 5:f.shim.attributeOverrides["AXEnabled"] = (.cannotComplete,nil)
            default:f.shim.attributeOverrides["AXEnabled"] = (.noValue,nil)
            }
            XCTAssertEqual(try f.execute("replace",fields:text,timeoutMS:1000).dispatch,.notDispatched)
            XCTAssertTrue(f.shim.writes.isEmpty)
        }
    }
    func testChangedDraftAndLateReadOnlyStatePreventSetter() throws {
        let f=try fixture();f.shim.value = .cf("changed" as CFString)
        XCTAssertEqual(try f.execute("replace",fields:text,timeoutMS:1000).dispatch,.notDispatched)
        XCTAssertTrue(f.shim.writes.isEmpty)
        let late=try fixture();late.shim.onSettable = { late.shim.writable=false }
        XCTAssertEqual(try late.execute("replace",fields:text,timeoutMS:1000).dispatch,.notDispatched)
        XCTAssertTrue(late.shim.writes.isEmpty)
    }
    func testDocumentDescriptionIsExplicitlyOmittedWhileOtherFailuresRemainIncomplete() throws {
        let f=try fixture();f.shim.attributeOverrides["AXDescription"] = (.failure,nil)
        let context=try NativeAXReadOnlyService.context(timeoutNanoseconds:1_000_000_000,cancellation:nil)
        let snapshot=NativeAXSnapshotter(backend:f.backend,registry:f.registry,authority:f.authority,snapshotGeneration:{2})
        let observation=try snapshot.observe(window:f.shim.window,scopeDescription:"test",maximumDepth:4,maximumNodes:20,pageSize:10,includeValues:true,context:context)
        let node=try XCTUnwrap(observation.nodes.first { $0.role == "AXTextArea" })
        XCTAssertEqual(node.attributes.first { $0.name == "AXDescription" }?.availability,.omitted)
        // The window's unrelated description error is still a coverage failure.
        XCTAssertEqual(observation.coverage.verdict,.incomplete)
    }
}
