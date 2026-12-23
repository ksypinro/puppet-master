import AppKit
import ApplicationServices
import Foundation

final class AccessibilityReader {
    private(set) var nodeCount = 0
    private var didTruncate = false
    private let nodeLimit = 1500
    private let maxDepth = 24
    private let snapshotID: String
    private let includeValues: Bool

    init(snapshotID: String = UUID().uuidString.lowercased(), includeValues: Bool = false) {
        self.snapshotID = snapshotID
        self.includeValues = includeValues
    }

    func observe(bundleID: String, pid requestedPID: Int32?, windowTitle: String?) throws -> Observation {
        try HostPolicy.requirePermitted(bundleID: bundleID)
        guard AXIsProcessTrusted() else {
            throw DriverError(code: "PERMISSION_REQUIRED", message: "Accessibility permission is not ready for this process. The doctor command does not prompt for it.")
        }
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier == bundleID && (requestedPID == nil || $0.processIdentifier == requestedPID)
        }
        guard apps.count == 1, let app = apps.first else {
            if apps.count > 1 {
                throw DriverError(code: "AMBIGUOUS_TARGET", message: "More than one matching application process is running; provide its PID.")
            }
            throw DriverError(code: "TARGET_LOST", message: "No matching running application was found.")
        }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 1.0)
        let windows = copyElements(appElement, kAXWindowsAttribute as CFString)
        guard !windows.isEmpty else {
            throw DriverError(code: "OBSERVATION_UNAVAILABLE", message: "The application exposes no accessible windows.")
        }
        let chosen: AXUIElement
        if let windowTitle {
            let matches = windows.filter { stringAttribute($0, kAXTitleAttribute as CFString) == windowTitle }
            guard matches.count == 1, let first = matches.first else {
                throw DriverError(code: matches.isEmpty ? "TARGET_LOST" : "AMBIGUOUS_TARGET", message: "The requested window title did not resolve uniquely.")
            }
            chosen = first
        } else if windows.count == 1, let first = windows.first {
            chosen = first
        } else {
            throw DriverError(code: "AMBIGUOUS_TARGET", message: "The application has multiple windows; specify an exact window title.")
        }
        nodeCount = 0
        didTruncate = false
        let root = serialize(chosen, path: "0", depth: 0)
        let title = stringAttribute(chosen, kAXTitleAttribute as CFString)
        let info = AppInfo(
            pid: app.processIdentifier,
            bundleID: app.bundleIdentifier,
            name: app.localizedName ?? bundleID,
            active: NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
            startTimeNS: processStartTimeNS(app),
            startTimeClock: "unix_epoch",
            startTimeResolutionNS: "1000000",
            generationToken: processStartTimeNS(app).map { "\(bundleID):\(app.processIdentifier):\($0)" }
        )
        guard info.startTimeNS != nil else {
            throw DriverError(code: "IDENTITY_UNAVAILABLE", message: "The process start time is unavailable; the observation cannot issue mutation references.")
        }
        let observation = Observation(
            snapshotID: snapshotID,
            observedAt: ISO8601DateFormatter().string(from: Date()),
            process: info,
            windowTitle: title,
            elements: [root],
            coverage: Coverage(maxNodes: nodeLimit, returnedNodes: nodeCount, truncated: didTruncate, scope: "one_window"),
            coordinateSpace: "accessibility_screen_points"
        )
        try Journal(directory: RuntimePaths.stateDirectory).save(observation)
        return observation
    }

    /// v1 snapshots are descriptive evidence and cannot create v2 mutation authority.
    /// Historical v1 results remain readable before any live trust/target checks.
    func perform(_ request: ActionRequest, pendingProfileToken: String? = nil, ownedLease: MutationLease? = nil) throws -> ActionResult {
        try HostPolicy.requirePermitted(bundleID: request.target.bundleID)
        guard (1...60_000).contains(request.timeoutMS) else {
            throw DriverError(code: "INVALID_REQUEST", message: "timeout_ms must be between 1 and 60000.")
        }
        let journal = try Journal(directory: RuntimePaths.stateDirectory)
        if let original = try journal.existingResult(request: request, encodedRequest: JSONEncoder.sorted.encode(request)) {
            return original
        }
        throw DriverError(code: "MIGRATION_REQUIRED", message: "Observe through native.observe v2 and use its opaque reference with native.action. Legacy tree-path snapshots cannot authorize new mutations.")
    }

    private func serialize(_ element: AXUIElement, path: String, depth: Int) -> UIElement {
        nodeCount += 1
        var actionNames: CFArray?
        _ = AXUIElementCopyActionNames(element, &actionNames)
        let actions = (actionNames as? [String]) ?? []
        if nodeCount >= nodeLimit || depth >= maxDepth {
            didTruncate = true
            return makeElement(element, path: path, actions: actions, children: [])
        }
        let childElements = copyElements(element, kAXChildrenAttribute as CFString)
        var children: [UIElement] = []
        for (index, child) in childElements.enumerated() {
            guard nodeCount < nodeLimit else { didTruncate = true; break }
            children.append(serialize(child, path: "\(path)/\(index)", depth: depth + 1))
        }
        return makeElement(element, path: path, actions: actions, children: children)
    }

    private func makeElement(_ element: AXUIElement, path: String, actions: [String], children: [UIElement]) -> UIElement {
        let role = stringAttribute(element, kAXRoleAttribute as CFString)
        let subrole = stringAttribute(element, kAXSubroleAttribute as CFString)
        let title = stringAttribute(element, kAXTitleAttribute as CFString)
        let identifier = stringAttribute(element, kAXIdentifierAttribute as CFString)
        let help = stringAttribute(element, kAXHelpAttribute as CFString)
        let value = textValue(element)
        let enabled = boolAttribute(element, kAXEnabledAttribute as CFString)
        let focused = boolAttribute(element, kAXFocusedAttribute as CFString)
        let bounds = frame(element)
        var unknown: [String: String] = [:]
        if role == nil { unknown["role"] = "accessibility_attribute_unavailable" }
        if subrole == nil { unknown["subrole"] = "accessibility_attribute_unavailable" }
        if title == nil { unknown["title"] = "accessibility_attribute_unavailable" }
        if identifier == nil { unknown["identifier"] = "accessibility_attribute_unavailable" }
        if help == nil { unknown["help"] = "accessibility_attribute_unavailable" }
        if value == nil { unknown["value"] = includeValues ? "not_readable_or_not_text" : "omitted_by_default" }
        if enabled == nil { unknown["enabled"] = "accessibility_attribute_unavailable" }
        if focused == nil { unknown["focused"] = "accessibility_attribute_unavailable" }
        if bounds == nil { unknown["frame"] = "position_or_size_unavailable" }
        return UIElement(ref: "\(snapshotID):\(path)", role: role, subrole: subrole, title: title, identifier: identifier, help: help, value: value, enabled: enabled, focused: focused, frame: bounds, unknownReasons: unknown, actions: actions, children: children)
    }

    private func textValue(_ element: AXUIElement) -> String? {
        guard includeValues else { return nil }
        let role = stringAttribute(element, kAXRoleAttribute as CFString)
        guard let subrole = stringAttribute(element, kAXSubroleAttribute as CFString),
              (role == (kAXTextFieldRole as String) || role == (kAXTextAreaRole as String) || role == (kAXStaticTextRole as String)),
              subrole != (kAXSecureTextFieldSubrole as String) else { return nil }
        return stringAttribute(element, kAXValueAttribute as CFString)
    }


}

private func copyElements(_ element: AXUIElement, _ attribute: CFString) -> [AXUIElement] {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return [] }
    return (value as? [AXUIElement]) ?? []
}

private func copyStrings(_ element: AXUIElement, _ attribute: CFString) -> [String] {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return [] }
    return (value as? [String]) ?? []
}

private func stringAttribute(_ element: AXUIElement, _ attribute: CFString) -> String? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
    return value as? String
}

private func boolAttribute(_ element: AXUIElement, _ attribute: CFString) -> Bool? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
    return (value as? NSNumber)?.boolValue
}

private func frame(_ element: AXUIElement) -> ElementFrame? {
    guard let position = point(element, kAXPositionAttribute as CFString),
          let size = sizeOf(element, kAXSizeAttribute as CFString) else { return nil }
    return ElementFrame(x: Double(position.x), y: Double(position.y), width: Double(size.width), height: Double(size.height), space: "accessibility_screen_points")
}

private func point(_ element: AXUIElement, _ attribute: CFString) -> CGPoint? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success, let value else { return nil }
    guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero
    guard AXValueGetValue(value as! AXValue, .cgPoint, &point) else { return nil }
    return point
}

private func sizeOf(_ element: AXUIElement, _ attribute: CFString) -> CGSize? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success, let value else { return nil }
    guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var size = CGSize.zero
    guard AXValueGetValue(value as! AXValue, .cgSize, &size) else { return nil }
    return size
}

func processMetrics(bundleID: String, pid: Int32, expectedStartTimeNS: String?) throws -> ProcessMetrics {
    try HostPolicy.requirePermitted(bundleID: bundleID)
    guard let app = NSWorkspace.shared.runningApplications.first(where: {
        $0.bundleIdentifier == bundleID && $0.processIdentifier == pid
    }), let start = processStartTimeNS(app), start == expectedStartTimeNS else {
        throw DriverError(code: "TARGET_LOST", message: "The process identity changed or its start time is unavailable.")
    }
    var info = proc_taskinfo()
    let size = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, Int32(MemoryLayout<proc_taskinfo>.size))
    guard size == MemoryLayout<proc_taskinfo>.size else {
        throw DriverError(code: "METRIC_UNAVAILABLE", message: "proc_pidinfo did not return a complete task record.")
    }
    let pageSize = sysconf(Int32(_SC_PAGESIZE))
    guard pageSize > 0 else { throw DriverError(code: "METRIC_UNAVAILABLE", message: "The host kernel page size could not be determined.") }
    return ProcessMetrics(
        sampledAt: ISO8601DateFormatter().string(from: Date()),
        process: AppInfo(pid: pid, bundleID: bundleID, name: app.localizedName ?? bundleID, active: NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, startTimeNS: start, startTimeClock: "unix_epoch", startTimeResolutionNS: "1000000", generationToken: "\(bundleID):\(pid):\(start)"),
        cpu: CPUCounters(userNS: String(info.pti_total_user), systemNS: String(info.pti_total_system), clock: "nanoseconds_since_process_start", cumulative: true),
        memory: ProcessMemory(residentBytes: String(info.pti_resident_size), virtualBytes: String(info.pti_virtual_size), pageins: String(info.pti_pageins), source: "proc_pidinfo_PROC_PIDTASKINFO", pageSizeBytes: String(pageSize))
    )
}

private struct HostCounterSnapshot {
    let cpu: [String: UInt64]
    let memoryPages: [String: UInt64]
}

func hostMetrics(intervalMS: Int) throws -> HostMetrics {
    guard (0...5000).contains(intervalMS) else {
        throw DriverError(code: "INVALID_REQUEST", message: "Host metric interval must be between 0 and 5000 milliseconds.")
    }
    let started = DispatchTime.now().uptimeNanoseconds
    let before = try readHostCounters()
    if intervalMS > 0 { Thread.sleep(forTimeInterval: Double(intervalMS) / 1000) }
    let after = try readHostCounters()
    let finished = DispatchTime.now().uptimeNanoseconds
    let totalBefore = before.cpu.values.reduce(UInt64(0), &+)
    let totalAfter = after.cpu.values.reduce(UInt64(0), &+)
    let idleDelta = after.cpu["idle"]!.subtractingReportingOverflow(before.cpu["idle"]!)
    let totalDelta = totalAfter.subtractingReportingOverflow(totalBefore)
    let cpuPercent: Double? = intervalMS > 0 && !idleDelta.overflow && !totalDelta.overflow && totalDelta.partialValue > 0
        ? max(0, min(100, 100 * (1 - Double(idleDelta.partialValue) / Double(totalDelta.partialValue)))) : nil
    let systemPageSize = sysconf(Int32(_SC_PAGESIZE))
    guard systemPageSize > 0 else { throw DriverError(code: "METRIC_UNAVAILABLE", message: "The host kernel page size could not be determined.") }
    let pageSize = UInt64(systemPageSize)
    func byteString(_ pages: UInt64) -> String {
        let product = pages.multipliedReportingOverflow(by: pageSize)
        return product.overflow ? "0" : String(product.partialValue)
    }
    let os = ProcessInfo.processInfo.operatingSystemVersion
    return HostMetrics(
        sampledAt: ISO8601DateFormatter().string(from: Date()), sampleStartedUptimeNS: String(started),
        sampleFinishedUptimeNS: String(finished), intervalMS: intervalMS, host: ProcessInfo.processInfo.hostName,
        osVersion: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)", pageSizeBytes: String(pageSize),
        cpuTicks: after.cpu.mapValues(String.init), cpuTickUnit: "mach_processor_clock_ticks", cpuSemantics: "cumulative_since_boot",
        cpuPercent: cpuPercent, memoryBytes: after.memoryPages.mapValues(byteString), memorySemantics: "instantaneous_page_counts_converted_to_bytes",
        disk: UnavailableMetric(value: nil, reason: "No version-pinned host disk collector is configured.", source: "unavailable"),
        network: UnavailableMetric(value: nil, reason: "No version-pinned host network collector is configured.", source: "unavailable"),
        energy: UnavailableMetric(value: nil, reason: "macOS does not expose a supported Activity Monitor-equivalent energy metric through this collector.", source: "unavailable"),
        driverProcessID: getpid(), captureOverheadIncluded: true
    )
}

private func readHostCounters() throws -> HostCounterSnapshot {
    var processorCount: natural_t = 0
    var processorInfo: processor_info_array_t?
    var infoCount: mach_msg_type_number_t = 0
    let result = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &processorCount, &processorInfo, &infoCount)
    guard result == KERN_SUCCESS, let processorInfo else {
        throw DriverError(code: "METRIC_UNAVAILABLE", message: "host_processor_info could not read host CPU counters (\(result)).")
    }
    defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: processorInfo), vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride)) }
    let states = Int(CPU_STATE_MAX)
    var cpu = ["user": UInt64(0), "system": UInt64(0), "nice": UInt64(0), "idle": UInt64(0)]
    let names = ["user", "system", "nice", "idle"]
    for processor in 0..<Int(processorCount) {
        for state in 0..<states {
            let raw = processorInfo[processor * states + state]
            cpu[names[state], default: 0] &+= UInt64(max(0, raw))
        }
    }
    var vm = vm_statistics64()
    var vmCount = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
    let vmResult = withUnsafeMutablePointer(to: &vm) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
            host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &vmCount)
        }
    }
    guard vmResult == KERN_SUCCESS else {
        throw DriverError(code: "METRIC_UNAVAILABLE", message: "host_statistics64 could not read host VM counters (\(vmResult)).")
    }
    let memory: [String: UInt64] = [
        "free_pages": UInt64(vm.free_count), "active_pages": UInt64(vm.active_count),
        "inactive_pages": UInt64(vm.inactive_count), "wired_pages": UInt64(vm.wire_count),
        "compressed_pages": UInt64(vm.compressor_page_count), "speculative_pages": UInt64(vm.speculative_count)
    ]
    return HostCounterSnapshot(cpu: cpu, memoryPages: memory)
}
