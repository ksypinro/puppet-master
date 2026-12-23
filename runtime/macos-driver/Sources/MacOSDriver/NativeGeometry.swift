import Foundation

struct NativeDesktopPoint: Codable, Equatable, Sendable {
    let x: Double
    let y: Double
    init?(x: Double, y: Double) { guard x.isFinite, y.isFinite else { return nil }; self.x = x; self.y = y }
}

struct NativeWindowLocalPoint: Codable, Equatable, Sendable {
    let x: Double
    let y: Double
    init?(x: Double, y: Double) { guard x.isFinite, y.isFinite else { return nil }; self.x = x; self.y = y }
}

struct NativeImagePixelPoint: Codable, Equatable, Sendable {
    let x: Double
    let y: Double
    init?(x: Double, y: Double) { guard x.isFinite, y.isFinite else { return nil }; self.x = x; self.y = y }
}

struct NativeRect: Equatable, Sendable {
    let minX: Double
    let minY: Double
    let maxX: Double
    let maxY: Double

    init?(x: Double, y: Double, width: Double, height: Double) {
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite, width > 0, height > 0,
              (x + width).isFinite, (y + height).isFinite else { return nil }
        minX = x; minY = y; maxX = x + width; maxY = y + height
    }

    var width: Double { maxX - minX }
    var height: Double { maxY - minY }
    var center: NativeDesktopPoint? { NativeDesktopPoint(x: minX + width / 2, y: minY + height / 2) }
    func contains(_ point: NativeDesktopPoint) -> Bool {
        point.x >= minX && point.x < maxX && point.y >= minY && point.y < maxY
    }
    func intersection(_ other: NativeRect) -> NativeRect? {
        NativeRect(x: max(minX, other.minX), y: max(minY, other.minY),
            width: min(maxX, other.maxX) - max(minX, other.minX),
            height: min(maxY, other.maxY) - max(minY, other.minY))
    }
    func inset(_ amount: Double) -> NativeRect? {
        guard amount.isFinite, amount >= 0 else { return nil }
        return NativeRect(x: minX + amount, y: minY + amount,
            width: width - 2 * amount, height: height - 2 * amount)
    }
}

struct NativeAffineTransform: Equatable, Sendable {
    let a: Double; let b: Double; let c: Double; let d: Double; let tx: Double; let ty: Double
    init?(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) {
        let values = [a, b, c, d, tx, ty]
        guard values.allSatisfy(\.isFinite), (a * d - b * c).isFinite, abs(a * d - b * c) > 1e-12 else { return nil }
        self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
    }
    func apply(x: Double, y: Double) -> NativeDesktopPoint? {
        NativeDesktopPoint(x: a * x + c * y + tx, y: b * x + d * y + ty)
    }
}

/// Capture-to-desktop conversion is accepted only for points inside an explicitly recorded
/// content rectangle and matching geometry generation. Letterbox/crop regions stay invalid.
struct NativeImageCoordinateMap: Sendable {
    let geometryGeneration: Int
    let imageWidth: Int
    let imageHeight: Int
    let validContentPixels: NativeRect
    let imageToDesktop: NativeAffineTransform

    func desktopPoint(_ point: NativeImagePixelPoint, expectedGeneration: Int) -> NativeDesktopPoint? {
        guard geometryGeneration == expectedGeneration, imageWidth > 0, imageHeight > 0,
              point.x >= 0, point.y >= 0, point.x < Double(imageWidth), point.y < Double(imageHeight),
              validContentPixels.minX >= 0, validContentPixels.minY >= 0,
              validContentPixels.maxX <= Double(imageWidth), validContentPixels.maxY <= Double(imageHeight),
              point.x >= validContentPixels.minX, point.x < validContentPixels.maxX,
              point.y >= validContentPixels.minY, point.y < validContentPixels.maxY else { return nil }
        return imageToDesktop.apply(x: point.x, y: point.y)
    }
}

struct NativeWindowCoordinateMap: Sendable {
    let geometryGeneration: Int
    let windowReference: NativeTargetRef
    let windowLocalToDesktop: NativeAffineTransform

    func desktopPoint(_ point: NativeWindowLocalPoint, expectedGeneration: Int,
                      expectedWindow: NativeTargetRef) -> NativeDesktopPoint? {
        guard geometryGeneration == expectedGeneration, windowReference == expectedWindow else { return nil }
        return windowLocalToDesktop.apply(x: point.x, y: point.y)
    }
}

struct NativeGeometrySnapshot: Sendable {
    let geometryGeneration: Int
    let displayTopologyGeneration: String
    let processGeneration: String
    let windowReference: NativeTargetRef
    let windowFrame: NativeRect
    let visibleWindowFrame: NativeRect
    let displayFrames: [NativeRect]
}

enum NativeGeometryError: Error, Equatable {
    case invalidTransform, staleGeneration, staleDisplayTopology, staleProcess
    case targetOutsideVisibleWindow, displayGap, hitMismatch, geometryUnavailable
}
