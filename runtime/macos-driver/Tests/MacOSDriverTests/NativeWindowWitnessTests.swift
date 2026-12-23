import XCTest
@testable import MacOSDriver

final class NativeWindowWitnessTests: XCTestCase {
    func testSnapshotsPreserveContinuityWithoutReusingActionReferences() {
        let registry = NativeWindowWitnessRegistry(); let window = AXHandle(); let other = AXHandle()
        let first = registry.witness(window: window, process: "process", now: 1) { $0 === $1 }
        XCTAssertEqual(first, registry.witness(window: window, process: "process", now: 2) { $0 === $1 })
        XCTAssertNotEqual(first, registry.witness(window: other, process: "process", now: 3) { $0 === $1 })
        registry.destroyed(window) { $0 === $1 }
        XCTAssertNotEqual(first, registry.witness(window: window, process: "process", now: 4) { $0 === $1 })
    }
    func testUnknownEqualityProcessRestartExpiryAndInvalidationLoseAuthority() {
        let registry = NativeWindowWitnessRegistry(); let window = AXHandle()
        let first = registry.witness(window: window, process: "p", now: 1) { $0 === $1 }
        XCTAssertNotEqual(first, registry.witness(window: window, process: "p", now: 2) { _, _ in nil })
        registry.destroyed(window) { _, _ in nil }
        XCTAssertNotEqual(first, registry.witness(window: window, process: "p", now: 3) { $0 === $1 })
        let second = registry.witness(window: window, process: "replacement", now: 4) { $0 === $1 }
        XCTAssertNotEqual(first, second)
        XCTAssertNotEqual(second, registry.witness(window: window, process: "replacement", now: 400_000_000_000) { $0 === $1 })
        registry.invalidateAll()
        XCTAssertNotEqual(second, registry.witness(window: window, process: "replacement", now: 400_000_000_001) { $0 === $1 })
    }
}
