import Foundation
@testable import MacOSDriver

final class FakeNativeClock: NativeMonotonicClock {
    var nowNanoseconds: UInt64
    init(now: UInt64 = 0) { nowNanoseconds = now }
    func advance(by nanoseconds: UInt64) { nowNanoseconds &+= nanoseconds }
}

final class FakeCancellationToken: NativeCancellationToken {
    var isCancelled = false
}

final class PoisonDependency {
    func unexpectedCall(_ description: String = "dependency") -> Never { preconditionFailure("Unexpected dependency call: \(description)") }
}
