import Foundation
import XCTest
@testable import MacOSDriver

final class NativeGeometryTests: XCTestCase {
    func testScaleNegativeOriginCropLetterboxAndStaleGeneration() throws {
        let transform = try XCTUnwrap(NativeAffineTransform(a: 0.5, b: 0, c: 0, d: 0.5, tx: -100, ty: 20))
        let map = NativeImageCoordinateMap(geometryGeneration: 2, imageWidth: 400, imageHeight: 200,
            validContentPixels: NativeRect(x: 20, y: 20, width: 360, height: 160)!, imageToDesktop: transform)
        XCTAssertEqual(map.desktopPoint(NativeImagePixelPoint(x: 100, y: 40)!, expectedGeneration: 2), NativeDesktopPoint(x: -50, y: 40))
        XCTAssertNil(map.desktopPoint(NativeImagePixelPoint(x: 10, y: 40)!, expectedGeneration: 2))
        XCTAssertNil(map.desktopPoint(NativeImagePixelPoint(x: 100, y: 40)!, expectedGeneration: 1))
        XCTAssertNil(map.desktopPoint(NativeImagePixelPoint(x: 400, y: 40)!, expectedGeneration: 2))
    }
    func testInvalidTransformsClippingAndDisplayGapBoundaries() {
        XCTAssertNil(NativeAffineTransform(a: 1, b: 1, c: 1, d: 1, tx: 0, ty: 0))
        XCTAssertNil(NativeAffineTransform(a: Double.greatestFiniteMagnitude, b: 0, c: 0, d: 2, tx: 0, ty: 0))
        XCTAssertNil(NativeDesktopPoint(x: .nan, y: 0))
        let rect = NativeRect(x: -100, y: 0, width: 100, height: 100)!
        XCTAssertFalse(rect.contains(NativeDesktopPoint(x: 0, y: 10)!))
        XCTAssertNil(rect.intersection(NativeRect(x: 1, y: 0, width: 10, height: 10)!))
    }
    func testContentRectangleEdgesAndInvalidCropFailClosed() throws {
        let t = try XCTUnwrap(NativeAffineTransform(a: 0, b: 0.5, c: -0.5, d: 0, tx: 100, ty: -200))
        let map = NativeImageCoordinateMap(geometryGeneration: 1, imageWidth: 200, imageHeight: 100,
            validContentPixels: NativeRect(x: 10, y: 10, width: 180, height: 80)!, imageToDesktop: t)
        XCTAssertEqual(map.desktopPoint(NativeImagePixelPoint(x: 10, y: 10)!, expectedGeneration: 1), NativeDesktopPoint(x: 95, y: -195))
        for p in [NativeImagePixelPoint(x: 190, y: 50)!, NativeImagePixelPoint(x: 50, y: 90)!] {
            XCTAssertNil(map.desktopPoint(p, expectedGeneration: 1))
        }
        let invalid = NativeImageCoordinateMap(geometryGeneration: 1, imageWidth: 200, imageHeight: 100,
            validContentPixels: NativeRect(x: -10, y: 0, width: 220, height: 100)!, imageToDesktop: t)
        XCTAssertNil(invalid.desktopPoint(NativeImagePixelPoint(x: 50, y: 50)!, expectedGeneration: 1))
    }
    func testPublicPointerRouteRefusesUnboundSpacesAndStaleGeneration() throws {
        let f = try NativeInputPlanFixture()
        for space in ["window_local_points", "image_pixels", "cocoa_screen_points"] {
            var g = f.geometry; g["coordinate_space"] = space
            XCTAssertThrowsError(try f.prepare(f.action("move", ["geometry": g])))
        }
        for space in ["desktop_points_top_left", "accessibility_screen_points"] {
            var g = f.geometry; g["coordinate_space"] = space
            XCTAssertEqual(try f.prepare(f.action("move", ["geometry": g])).sequence.units.count, 1)
            g["geometry_generation"] = 0
            XCTAssertThrowsError(try f.prepare(f.action("move", ["geometry": g])))
        }
    }
}
