import AppKit
import Foundation

/// Owned fixture workloads only. No Activity Monitor control or process sampling.
@MainActor
final class FixtureResourceWorkload {
    static let shared = FixtureResourceWorkload()
    private var running = false
    func start(_ mode: String, instance: String, command: String) {
        guard ["A01-DEFER-activity_monitor_comparison", "A01-DEFER-observer_overhead_latency"].contains(ProcessInfo.processInfo.environment["MACOS_DRIVER_FIXTURE_CASE_ID"] ?? ""),
              !running, ["idle", "cpu_one", "cpu_two", "memory"].contains(mode) else { return }
        running = true
        let workers = mode == "cpu_two" ? 2 : 1
        let group = DispatchGroup()
        for worker in 0..<workers {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                var memory = mode == "memory" ? [UInt8](repeating: 0, count: 32 * 1024 * 1024) : []
                for offset in stride(from: 0, to: memory.count, by: 4096) { memory[offset] = UInt8((offset / 4096) % 251) }
                func record(_ operation: String, iterations: UInt64) {
                    let state: [String: Any] = ["mode":mode,"command_id":command,"worker":worker,
                        "workers":workers,"thermal_state":ProcessInfo.processInfo.thermalState.rawValue,"low_power_mode":ProcessInfo.processInfo.isLowPowerModeEnabled,"allocation_bytes":memory.count,"iterations":String(iterations),"pid":getpid()]
                    if let bytes = try? JSONSerialization.data(withJSONObject:state,options:[.sortedKeys]), let value = String(data:bytes,encoding:.utf8) {
                        FixtureOracle.shared.record(instanceID:instance,controlID:"fixture.resource",operation:operation,value:value)
                    }
                }
                record("resource_started", iterations: 0)
                let duration: UInt64 = ProcessInfo.processInfo.environment["MACOS_DRIVER_FIXTURE_CASE_ID"] == "A01-DEFER-observer_overhead_latency" ? 30_000_000_000 : 20_000_000_000
                let deadline = DispatchTime.now().uptimeNanoseconds + duration
                var iterations: UInt64 = 0, checksum: UInt64 = 1
                while DispatchTime.now().uptimeNanoseconds < deadline {
                    if mode.hasPrefix("cpu_") {
                        for n in 0..<10_000 { checksum = checksum &* 1664525 &+ UInt64(n) &+ 1013904223 }
                        iterations &+= 10_000
                    } else { Thread.sleep(forTimeInterval:0.02); iterations &+= 1 }
                }
                // Keep touched memory alive through the complete measurement interval.
                checksum &+= UInt64(memory.reduce(0) { ($0 + Int($1)) % 65521 })
                record("resource_finished", iterations: iterations &+ (checksum == 0 ? 1 : 0))
                group.leave()
            }
        }
        group.notify(queue: .main) { self.running = false }
    }
}
