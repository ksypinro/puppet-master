import ApplicationServices
import Foundation

struct NativeHitIdentity: Equatable, Sendable {
    let elementReference: NativeTargetRef
    let windowReference: NativeTargetRef
}

protocol NativeHitTestProvider: Sendable {
    /// Returns identity only when a fresh hit-test result is proven to descend from the exact
    /// retained target and owning window. Unregistered overlays resolve to nil.
    func hitIdentity(at point: NativeDesktopPoint, context: AXCallContext) throws -> NativeHitIdentity?
}

final class NativeAXHitTestProvider: NativeHitTestProvider, @unchecked Sendable {
    private let backend: SystemAXBackend
    private let registry: NativeTargetRegistry
    private let authority: NativeTargetRegistryAuthority
    private let target: NativeTargetRef
    private let window: NativeTargetRef

    init(backend: SystemAXBackend, registry: NativeTargetRegistry, authority: NativeTargetRegistryAuthority,
         target: NativeTargetRef, window: NativeTargetRef) {
        self.backend = backend; self.registry = registry; self.authority = authority
        self.target = target; self.window = window
    }

    func hitIdentity(at point: NativeDesktopPoint, context: AXCallContext) throws -> NativeHitIdentity? {
        guard target.windowToken == window.elementToken,
              let targetHandle = try? registry.retainedHandle(for: target, authority: authority,
                  backend: backend, context: context),
              let windowHandle = try? registry.retainedHandle(for: window, authority: authority,
                  backend: backend, context: context),
              case .value(let hit) = backend.hitTest(at: point, context: context) else { return nil }
        var cursor: AXHandle? = hit
        var sawTarget = false
        for _ in 0..<64 {
            _ = try context.checkpoint()
            guard let current = cursor else { return nil }
            if backend.isEqual(current, targetHandle, context: context).isTrue { sawTarget = true }
            if backend.isEqual(current, windowHandle, context: context).isTrue {
                return sawTarget ? NativeHitIdentity(elementReference: target, windowReference: window) : nil
            }
            switch backend.copyAttribute(kAXParentAttribute as String, from: current, context: context) {
            case .value(.element(let parent)): cursor = parent
            case .absent: return nil
            case .failure: return nil
            default: return nil
            }
        }
        return nil
    }
}

private extension AXRead where Value == Bool {
    var isTrue: Bool { if case .value(true) = self { return true }; return false }
}

final class NativeHitValidator {
    typealias GeometryProvider = () throws -> NativeGeometrySnapshot
    private let geometry: GeometryProvider
    private let hitTest: NativeHitTestProvider

    init(geometry: @escaping GeometryProvider, hitTest: NativeHitTestProvider) {
        self.geometry = geometry
        self.hitTest = hitTest
    }

    func validateInteriorPoint(targetFrame: NativeRect, targetReference: NativeTargetRef,
                               expectedWindow: NativeTargetRef, expectedGeneration: Int,
                               expectedTopology: String, expectedProcessGeneration: String,
                               context: AXCallContext) throws -> NativeDesktopPoint {
        let current = try geometry()
        guard current.geometryGeneration == expectedGeneration else { throw NativeGeometryError.staleGeneration }
        guard current.displayTopologyGeneration == expectedTopology else { throw NativeGeometryError.staleDisplayTopology }
        guard current.processGeneration == expectedProcessGeneration,
              targetReference.processGeneration == expectedProcessGeneration,
              expectedWindow.processGeneration == expectedProcessGeneration else { throw NativeGeometryError.staleProcess }
        guard current.windowReference == expectedWindow,
              targetReference.windowToken == expectedWindow.elementToken else { throw NativeGeometryError.hitMismatch }
        guard let clipped = targetFrame.intersection(current.visibleWindowFrame)?.inset(1),
              let point = clipped.center else { throw NativeGeometryError.targetOutsideVisibleWindow }
        guard current.displayFrames.contains(where: { $0.contains(point) }) else { throw NativeGeometryError.displayGap }
        _ = try context.checkpoint()
        guard let hit = try hitTest.hitIdentity(at: point, context: context),
              hit.elementReference == targetReference, hit.windowReference == expectedWindow else {
            throw NativeGeometryError.hitMismatch
        }
        _ = try context.checkpoint()
        let refreshed = try geometry()
        guard refreshed.geometryGeneration == expectedGeneration,
              refreshed.displayTopologyGeneration == expectedTopology,
              refreshed.processGeneration == expectedProcessGeneration,
              refreshed.windowReference == expectedWindow,
              refreshed.visibleWindowFrame.contains(point) else { throw NativeGeometryError.staleGeneration }
        return point
    }

    func validateImagePoint(_ imagePoint: NativeImagePixelPoint, mapping: NativeImageCoordinateMap,
                            expectedGeneration: Int, targetReference: NativeTargetRef,
                            expectedWindow: NativeTargetRef, expectedTopology: String,
                            expectedProcessGeneration: String, context: AXCallContext) throws -> NativeDesktopPoint {
        guard let point = mapping.desktopPoint(imagePoint, expectedGeneration: expectedGeneration) else {
            throw NativeGeometryError.staleGeneration
        }
        let current = try geometry()
        guard current.geometryGeneration == expectedGeneration else { throw NativeGeometryError.staleGeneration }
        guard current.displayTopologyGeneration == expectedTopology else { throw NativeGeometryError.staleDisplayTopology }
        guard current.processGeneration == expectedProcessGeneration,
              current.windowReference == expectedWindow,
              targetReference.processGeneration == expectedProcessGeneration,
              expectedWindow.processGeneration == expectedProcessGeneration,
              targetReference.windowToken == expectedWindow.elementToken else { throw NativeGeometryError.staleProcess }
        guard current.displayFrames.contains(where: { $0.contains(point) }),
              current.visibleWindowFrame.contains(point) else { throw NativeGeometryError.targetOutsideVisibleWindow }
        _ = try context.checkpoint()
        guard let hit = try hitTest.hitIdentity(at: point, context: context),
              hit.elementReference == targetReference, hit.windowReference == expectedWindow else {
            throw NativeGeometryError.hitMismatch
        }
        let refreshed = try geometry()
        guard refreshed.geometryGeneration == expectedGeneration,
              refreshed.displayTopologyGeneration == expectedTopology,
              refreshed.processGeneration == expectedProcessGeneration,
              refreshed.windowReference == expectedWindow,
              refreshed.visibleWindowFrame.contains(point),
              refreshed.displayFrames.contains(where: { $0.contains(point) }) else { throw NativeGeometryError.staleGeneration }
        return point
    }
}
