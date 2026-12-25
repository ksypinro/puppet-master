import Darwin
import Foundation
import XCTest
@testable import MacOSDriver

private final class LifecycleFakeClock: NativeMonotonicClock {
    var nowNanoseconds: UInt64 = 10
}

private final class LifecycleFakeLauncher: NativeProcessLauncher {
    var identities: [Int32: String] = [:]
    var launched = 0
    var killed: [Int32] = []
    var mismatch = false
    var readinessFailure: NativeSupervisorError?
    func launch(executable: String, arguments: [String], identity: NativeServiceIdentity) throws -> NativeOwnedProcess {
        launched += 1
        let pid: Int32 = 991
        identities[pid] = "start-1"
        return NativeOwnedProcess(pid: pid, processStartIdentity: "start-1", instanceID: mismatch ? "wrong" : identity.instanceID, executableIdentity: identity.executableIdentity)
    }
    func currentStartIdentity(pid: Int32) -> String? { identities[pid] }
    func terminate(pid: Int32) throws { killed.append(pid); identities.removeValue(forKey: pid) }
    func awaitReadiness(identity: NativeServiceIdentity, timeout: TimeInterval) throws -> NativeServiceIdentity {
        if let readinessFailure { throw readinessFailure }
        return identity
    }
}

private final class LifecycleFakeRecords: NativeOwnedRecordStore {
    var record: NativeOwnedProcess?
    func load() throws -> NativeOwnedProcess? { record }
    func save(_ record: NativeOwnedProcess) throws { self.record = record }
    func clear() throws { record = nil }
}

private final class LifecycleFakeTransport: NativeLifecycleControlTransport {
    var operations: [String] = []
    var onRequest: (() -> Void)?
    let status: NativeLifecycleStatus
    init(status: NativeLifecycleStatus) { self.status = status }
    func request(operation: String, identity: NativeServiceIdentity) throws -> NativeLifecycleStatus {
        operations.append(operation)
        onRequest?()
        return status
    }
}

private final class LifecycleConcurrentResults: @unchecked Sendable {
    private let lock = NSLock()
    private var storedIdentities: [NativeServiceIdentity] = []
    private var storedFailures: [Error] = []
    func append(_ identity: NativeServiceIdentity) { lock.lock(); storedIdentities.append(identity); lock.unlock() }
    func append(_ error: Error) { lock.lock(); storedFailures.append(error); lock.unlock() }
    var identities: [NativeServiceIdentity] { lock.lock(); defer { lock.unlock() }; return storedIdentities }
    var failures: [Error] { lock.lock(); defer { lock.unlock() }; return storedFailures }
}

final class NativeLifecycleTests: XCTestCase {
    func testExitedChildHasNoLiveIdentityBeforeReaping() throws {
        let argument = strdup("/usr/bin/true")!
        defer { free(argument) }
        var argv: [UnsafeMutablePointer<CChar>?] = [argument, nil]
        var pid: pid_t = 0
        let status = argv.withUnsafeMutableBufferPointer {
            posix_spawn(&pid, "/usr/bin/true", nil, nil, $0.baseAddress, environ)
        }
        XCTAssertEqual(status, 0)
        guard status == 0 else { return }
        defer { var exitStatus: Int32 = 0; _ = waitpid(pid, &exitStatus, 0) }
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            var info = proc_bsdinfo()
            let size = proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
            if size == MemoryLayout<proc_bsdinfo>.size && info.pbi_status == UInt32(SZOMB) {
                XCTAssertNil(NativeSupervisor.processStartIdentityFor(pid))
                return
            }
            if size == 0, NativeSupervisor.processStartIdentityFor(pid) == nil { return }
            Thread.sleep(forTimeInterval: 0.005)
        }
        XCTFail("owned child did not exit within the bounded wait")
    }

    private var temporaryDirectories: [URL] = []
    override func tearDown() {
        for directory in temporaryDirectories { try? FileManager.default.removeItem(at: directory) }
        temporaryDirectories.removeAll()
        super.tearDown()
    }

    private func configuration() -> NativeSupervisorConfiguration {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("native-lifecycle-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        temporaryDirectories.append(directory)
        return NativeSupervisorConfiguration(stateDirectory: directory, executablePath: "/fake/macos-driver", executableIdentity: "digest", buildVersion: "0.1.0", protocolVersion: 1, startupTimeout: 0.1, lockTimeout: 0.1, idleTimeout: 0.1, maximumStartupTimeout: 0.2)
    }

    private func make(_ launcher: LifecycleFakeLauncher = LifecycleFakeLauncher(), records: LifecycleFakeRecords = LifecycleFakeRecords()) -> (NativeSupervisor, LifecycleFakeLauncher, LifecycleFakeRecords) {
        let config = configuration()
        return (NativeSupervisor(configuration: config, launcher: launcher, clock: LifecycleFakeClock(), records: records), launcher, records)
    }

    func testConcurrentStartReturnsSingleIdentity() throws {
        let (supervisor, launcher, _) = make()
        let group = DispatchGroup(); let queue = DispatchQueue(label: "lifecycle", attributes: .concurrent)
        let results = LifecycleConcurrentResults()
        for _ in 0..<8 { group.enter(); queue.async { defer { group.leave() }; do { results.append(try supervisor.start()) } catch { results.append(error) } } }
        XCTAssertEqual(group.wait(timeout: .now() + 2), .success)
        XCTAssertTrue(results.failures.isEmpty); XCTAssertEqual(Set(results.identities.map(\.instanceID)).count, 1); XCTAssertEqual(launcher.launched, 1)
    }

    func testSeparateSupervisorsShareCrossProcessStartupLock() throws {
        let config = configuration()
        let launcher = LifecycleFakeLauncher()
        let records = LifecycleFakeRecords()
        let first = NativeSupervisor(configuration: config, launcher: launcher, clock: LifecycleFakeClock(), records: records)
        let second = NativeSupervisor(configuration: config, launcher: launcher, clock: LifecycleFakeClock(), records: records)
        let group = DispatchGroup(); let queue = DispatchQueue(label: "lifecycle-cross-process-lock", attributes: .concurrent)
        let results = LifecycleConcurrentResults()
        for supervisor in [first, second] {
            group.enter(); queue.async { defer { group.leave() }; do { results.append(try supervisor.start()) } catch { results.append(error) } }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 2), .success)
        XCTAssertTrue(results.failures.isEmpty); XCTAssertEqual(results.identities.count, 2)
        XCTAssertEqual(results.identities[0].instanceID, results.identities[1].instanceID); XCTAssertEqual(launcher.launched, 1)
    }

    func testMismatchedChildIdentityRejected() {
        let launcher = LifecycleFakeLauncher(); launcher.mismatch = true
        let (supervisor, _, _) = make(launcher)
        XCTAssertThrowsError(try supervisor.start())
        XCTAssertEqual(supervisor.status().0, .failed)
    }

    func testStaleRecordNeverKillsOrClearsReusedPID() throws {
        let launcher = LifecycleFakeLauncher(); launcher.identities[991] = "different-start"
        let records = LifecycleFakeRecords(); records.record = NativeOwnedProcess(pid: 991, processStartIdentity: "old-start", instanceID: "old", executableIdentity: "digest")
        // The new service receives another PID; 991 represents a reused unrelated process.
        launcher.identities[992] = "new-start"
        struct TwoPIDLauncher: NativeProcessLauncher {
            let base: LifecycleFakeLauncher
            func launch(executable: String, arguments: [String], identity: NativeServiceIdentity) throws -> NativeOwnedProcess {
                NativeOwnedProcess(pid: 992, processStartIdentity: "new-start", instanceID: identity.instanceID, executableIdentity: identity.executableIdentity)
            }
            func currentStartIdentity(pid: Int32) -> String? { base.currentStartIdentity(pid: pid) }
            func terminate(pid: Int32) throws { try base.terminate(pid: pid) }
            func awaitReadiness(identity: NativeServiceIdentity, timeout: TimeInterval) throws -> NativeServiceIdentity { identity }
        }
        let config = configuration()
        let supervisor = NativeSupervisor(configuration: config, launcher: TwoPIDLauncher(base: launcher), clock: LifecycleFakeClock(), records: records)
        XCTAssertThrowsError(try supervisor.start())
        XCTAssertTrue(launcher.killed.isEmpty); XCTAssertEqual(records.record?.pid, 991)
        XCTAssertEqual(records.record?.processStartIdentity, "old-start")
    }

    func testReadinessRejectsWrongBinaryAndProtocol() {
        let launcher = LifecycleFakeLauncher(); launcher.readinessFailure = .identityMismatch
        let (supervisor, _, records) = make(launcher)
        XCTAssertThrowsError(try supervisor.start())
        XCTAssertNil(records.record)
    }

    func testReadinessTimeoutDoesNotPersistOwnedRecord() {
        let launcher = LifecycleFakeLauncher(); launcher.readinessFailure = .timeout
        let (supervisor, _, records) = make(launcher)
        XCTAssertThrowsError(try supervisor.start())
        XCTAssertNil(records.record); XCTAssertEqual(launcher.killed, [991])
    }

    func testCloseRefusesOutstandingWorkThenStopsOwnedIdentity() throws {
        let (supervisor, launcher, _) = make(); _ = try supervisor.start()
        supervisor.setOutstanding(activeMutations: 1, heldInput: false, unresolvedWork: false)
        XCTAssertThrowsError(try supervisor.close())
        XCTAssertTrue(launcher.killed.isEmpty)
        supervisor.setOutstanding(activeMutations: 0, heldInput: false, unresolvedWork: false)
        XCTAssertTrue(try supervisor.close()); XCTAssertEqual(launcher.killed, [991])
    }

    func testHeldInputAndUnresolvedWorkRefuseIdleShutdown() throws {
        let (supervisor, launcher, _) = make(); _ = try supervisor.start()
        supervisor.setOutstanding(activeMutations: 0, heldInput: true, unresolvedWork: false)
        XCTAssertThrowsError(try supervisor.shutdownIfIdle())
        supervisor.setOutstanding(activeMutations: 0, heldInput: false, unresolvedWork: true)
        XCTAssertThrowsError(try supervisor.shutdownIfIdle()); XCTAssertTrue(launcher.killed.isEmpty)
    }

    func testPublicStatusUsesControlTransportWithoutStartingService() throws {
        let records = LifecycleFakeRecords()
        records.record = NativeOwnedProcess(pid: 991, processStartIdentity: "start-1", instanceID: "instance-1", executableIdentity: "digest")
        let launcher = LifecycleFakeLauncher(); launcher.identities[991] = "start-1"
        let transport = LifecycleFakeTransport(status: NativeLifecycleStatus(state: "ready", sessionID: "instance-1", instanceID: "instance-1", processID: 991, executableIdentity: "digest", buildVersion: "0.1.0", protocolVersion: NativeIPC.protocolVersion, ready: true, closeRefused: false, message: nil))
        let result = try NativeServiceLifecycle.handlePublic(sessionRequest(.sessionStatus), directory: URL(fileURLWithPath: "/unused"), records: records, launcher: launcher, transport: transport)
        XCTAssertEqual(result.state, "ready"); XCTAssertEqual(transport.operations, ["status"]); XCTAssertEqual(launcher.launched, 0)
    }

    func testPublicCloseRequiresServiceExitBeforeClearingOwnershipRecord() throws {
        let records = LifecycleFakeRecords()
        records.record = NativeOwnedProcess(pid: 991, processStartIdentity: "start-1", instanceID: "instance-1", executableIdentity: "digest")
        let launcher = LifecycleFakeLauncher(); launcher.identities[991] = "start-1"
        let transport = LifecycleFakeTransport(status: NativeLifecycleStatus(state: "stopped", sessionID: "instance-1", instanceID: "instance-1", processID: 991, executableIdentity: "digest", buildVersion: "0.1.0", protocolVersion: NativeIPC.protocolVersion, ready: false, closeRefused: false, message: nil))
        transport.onRequest = { launcher.identities.removeValue(forKey: 991) }
        let result = try NativeServiceLifecycle.handlePublic(sessionRequest(.sessionClose), directory: URL(fileURLWithPath: "/unused"), records: records, launcher: launcher, transport: transport)
        XCTAssertEqual(result.state, "stopped"); XCTAssertEqual(transport.operations, ["close"]); XCTAssertNil(records.record); XCTAssertTrue(launcher.killed.isEmpty)
    }

    func testPublicCloseRefusalPreservesOwnedRecord() throws {
        let records = LifecycleFakeRecords()
        records.record = NativeOwnedProcess(pid: 991, processStartIdentity: "start-1", instanceID: "instance-1", executableIdentity: "digest")
        let launcher = LifecycleFakeLauncher(); launcher.identities[991] = "start-1"
        let transport = LifecycleFakeTransport(status: NativeLifecycleStatus(state: "ready", sessionID: "instance-1", instanceID: "instance-1", processID: 991, executableIdentity: "digest", buildVersion: "0.1.0", protocolVersion: NativeIPC.protocolVersion, ready: true, closeRefused: true, message: "busy"))
        let result = try NativeServiceLifecycle.handlePublic(sessionRequest(.sessionClose), directory: URL(fileURLWithPath: "/unused"), records: records, launcher: launcher, transport: transport)
        XCTAssertTrue(result.closeRefused); XCTAssertNotNil(records.record); XCTAssertTrue(launcher.killed.isEmpty)
    }

    private func sessionRequest(_ operation: NativeOperation) -> NativeRequestEnvelope {
        let payload = NativeRequestPayload.sessionStatus(NativeSessionPayload(sessionID: nil))
        return NativeRequestEnvelope(schema: "macos.driver.native_request", schemaVersion: 2, requestID: "request", operation: operation, payload: payload)
    }

    func testStartDoesNotTouchJournalOrPermissionAPI() throws {
        // The key exists on a Mac where the driver has been used, so compare it instead of expecting none.
        let key = RuntimePaths.stateDirectory.appendingPathComponent("fingerprint.key").path
        let changed = { try? FileManager.default.attributesOfItem(atPath: key)[.modificationDate] as? Date }
        let before = changed()
        let (supervisor, _, _) = make()
        let identity = try supervisor.start()
        XCTAssertEqual(identity.instanceID.count, 36)
        XCTAssertEqual(changed(), before)
    }
}
