import Foundation

protocol NativeMonotonicClock { var nowNanoseconds: UInt64 { get } }
protocol NativeCancellationToken { var isCancelled: Bool { get } }
struct NativeEventPrefix: Equatable { let attempted: Int; let emitted: Int }
protocol NativeEventEmitter { func emit(_ events: [NativeEvent]) -> NativeEventPrefix }
struct NativeEvent: Equatable { let kind: String; let code: Int }
protocol NativeJournalStore { func append(_ record: NativeJournalRecord) throws; func records() throws -> [NativeJournalRecord] }
struct NativeJournalRecord: Codable, Equatable { let sequence: UInt64; let kind: String; let monotonicNanoseconds: UInt64; let context: String }
protocol NativeProcessIdentityProvider { func identity(for processID: Int32) -> NativeProcessIdentity? }
struct NativeProcessIdentity: Codable, Equatable { let processID: Int32; let startTimeNanoseconds: UInt64; let executableIdentifier: String }

/// DTOs above are safe for serialization where noted. AX handles and CoreFoundation objects
/// stay exclusively on the worker executor; protocols do not imply Sendable across IPC.
