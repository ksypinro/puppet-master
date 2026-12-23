import XCTest
@testable import MacOSDriver

final class NativeInterfaceTests: XCTestCase {
    private func context() throws -> AXCallContext {
        let clock = FakeNativeClock()
        let generation = NativeCancellationGeneration(value: 0)
        return AXCallContext(deadline: try NativeDeadline.after(nanoseconds: 1_000_000_000, clock: clock), cancellation: LocalGeneration(), expectedGeneration: generation, token: nil, perCallCapNanoseconds: 250_000_000)
    }
    func testGraphDiscoveryDuplicateChildrenAndTypedWrite() throws {
        var root = FakeAXBackend.Node(); root.children = ["child", "child"]
        var child = FakeAXBackend.Node(); child.attributes["role"] = .string("button"); child.settable.insert("value")
        let backend = FakeAXBackend(nodes: ["root": root, "child": child])
        let r=backend.handle("root")
        let c = try context()
        guard case .value(2) = backend.childCount(of:r, context:c), case .value(let a)=backend.child(at:0,of:r,context:c), case .value(let b)=backend.child(at:1,of:r,context:c) else { return XCTFail("graph reads failed") }
        if case .value(true) = backend.isEqual(a,b,context:c) {} else { XCTFail("identity comparison failed") }; XCTAssertEqual(backend.calls.count,3)
        if case .value(true) = backend.isAttributeSettable("value", on:a,context:c) {} else { XCTFail("settable capability missing") }
        _ = backend.setAttribute("value", value:.string("secret"), on:a,context:c)
        XCTAssertEqual(backend.copyAttribute("value", from:a,context:c).isString, "secret")
    }
    func testKnownAbsenceTimeoutAndPerCallFault() throws {
        let backend=FakeAXBackend(nodes:["n":FakeAXBackend.Node()]); let h=backend.handle("n")
        let c = try context()
        if case .absent = backend.copyAttribute("missing",from:h,context:c) {} else { XCTFail("expected known absence") }
        let faultCall=FakeAXBackend.Call.actions("n"); backend.inject(AXFailure(kind:.timeout,nativeCode: -25204,context:.actionDiscovery),for:faultCall)
        if case .failure(let f)=backend.actionNames(of:h,context:try context()) { XCTAssertEqual(f.kind,.timeout); XCTAssertEqual(f.nativeCode,-25204) } else { XCTFail("expected timeout") }
        XCTAssertEqual(backend.calls.count,2)
    }
    func testIdentityReplacementOwnershipBarrierAndPoison() throws {
        let backend=FakeAXBackend(nodes:["n":FakeAXBackend.Node()]); let h=backend.handle("n"); let same=backend.handle("n")
        let c=try context()
        if case .value(true)=backend.owns(h,context:c) {} else { XCTFail("ownership failed") }; if case .value(true)=backend.isEqual(h,same,context:c) {} else { XCTFail("equality failed") }; backend.replaceIdentity(of:"n"); if case .value(false)=backend.isEqual(h,same,context:c) {} else { XCTFail("replacement equality failed") }
        backend.barrier = { }; _ = backend.childCount(of:h,context:c); XCTAssertTrue(backend.barrierReached)
        let poison=FakeAXBackend(nodes:["unused":FakeAXBackend.Node()],poisonUnexpectedCalls:true)
        XCTAssertTrue(poison.calls.isEmpty, "unexpected AX calls against this dependency trap")
    }
    func testClockAndEmitterReportsOnlyAttemptedAndEmittedPrefix() {
        let clock=FakeNativeClock(now:10); clock.advance(by:5); XCTAssertEqual(clock.nowNanoseconds,15)
        let token=FakeCancellationToken(); XCTAssertFalse(token.isCancelled); token.isCancelled=true; XCTAssertTrue(token.isCancelled)
        let result=NativeEventPrefix(attempted:3,emitted:2); XCTAssertEqual(result.attempted,3); XCTAssertEqual(result.emitted,2)
        XCTAssertFalse(String(describing: result).contains("accepted"))
    }
    func testNoSystemAXOrEventInvocationInInterfaceSources() throws {
        let root=URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/MacOSDriver")
        let files=try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil).filter{$0.pathExtension=="swift"}
        for file in files where ["AXBackend.swift","NativeRuntimeInterfaces.swift"].contains(file.lastPathComponent) {
            let source=try String(contentsOf:file,encoding:.utf8)
            XCTAssertFalse(source.contains("AXUIElement")); XCTAssertFalse(source.contains("CGEventPost")); XCTAssertFalse(source.contains("NSEvent"))
        }
    }
}

private final class LocalGeneration: NativeCancellationGenerationSource { let currentGeneration = NativeCancellationGeneration(value: 0) }

private extension AXRead where Value == AXAttributeValue { var isString: String? { if case .value(.string(let s)) = self { return s }; return nil } }
