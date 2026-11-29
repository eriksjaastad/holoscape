import XCTest
import AppKit
@testable import Holoscape

/// Amplify Task 7.2 — ShapedContentView hitTest override.
///
/// Pins the click-through contract: when a sampler is installed and
/// a point falls OUTSIDE the polygon region, `hitTest(_:)` returns
/// nil so the window server passes the event through. When no sampler
/// is installed, behavior is identical to a plain NSView.
@MainActor
final class ShapedContentViewTests: XCTestCase {

    func testHitTestWithoutSamplerDelegatesToSuper() {
        let view = ShapedContentView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        let child = NSView(frame: NSRect(x: 50, y: 50, width: 100, height: 100))
        view.addSubview(child)

        // super.hitTest returns the deepest hittable subview at the
        // point, or the view itself. Without a sampler, ShapedContentView
        // is identical to a plain NSView.
        let insideChild = view.hitTest(NSPoint(x: 75, y: 75))
        XCTAssertNotNil(insideChild,
                        "With no sampler, every in-bounds point must resolve to some view")
    }

    func testHitTestWithSamplerRejectsOutsidePoints() {
        let view = ShapedContentView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        // Triangle covering the left half of the view.
        view.sampler = HitRegionSampler(polygons: [
            Polygon(points: [
                Point(x: 0, y: 0),
                Point(x: 100, y: 0),
                Point(x: 50, y: 200),
            ]),
        ])

        // Point inside the triangle — inside the sampler.
        XCTAssertNotNil(view.hitTest(NSPoint(x: 50, y: 50)),
                        "Inside-polygon point must resolve to a view (click-through off)")
        // Point outside the triangle, inside the view bounds — click-through.
        XCTAssertNil(view.hitTest(NSPoint(x: 180, y: 100)),
                     "Outside-polygon point must return nil so the window server passes the event through")
    }

    func testHitTestWithNilSamplerAfterHavingSamplerClearsBehavior() {
        // Matches the MainWindowController transition-out-of-shaped
        // path: sampler is set, later cleared, and hitTest must
        // revert to super.hitTest (accept every point).
        let view = ShapedContentView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        view.sampler = HitRegionSampler(polygons: [
            Polygon(points: [
                Point(x: 0, y: 0),
                Point(x: 10, y: 0),
                Point(x: 5, y: 10),
            ]),
        ])
        XCTAssertNil(view.hitTest(NSPoint(x: 100, y: 100)),
                     "Precondition: sampler rejects the outside point")

        view.sampler = nil
        XCTAssertNotNil(view.hitTest(NSPoint(x: 100, y: 100)),
                        "Clearing the sampler must restore super.hitTest behavior")
    }

    func testWindowDragOverlayHitTestUsesLocalCoordinates() {
        let overlay = WindowDragOverlay(frame: NSRect(x: 100, y: 600, width: 300, height: 40))

        XCTAssertTrue(overlay.hitTest(NSPoint(x: 10, y: 10)) === overlay,
                      "Overlay hitTest receives local coordinates; non-zero frame origins must not offset the point twice")
        XCTAssertNil(overlay.hitTest(NSPoint(x: 310, y: 10)))
    }

    func testChromeDragRegionWinsRootHitTest() {
        let view = ShapedContentView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let child = NSView(frame: NSRect(x: 0, y: 250, width: 400, height: 50))
        view.addSubview(child)
        view.chromeDragRegions = [CGRect(x: 0, y: 250, width: 400, height: 50)]

        XCTAssertTrue(view.hitTest(NSPoint(x: 100, y: 270)) === view,
                      "Chrome drag regions must route directly to ShapedContentView so performDrag can run")
    }

    func testChromeDragRegionRespectsExclusions() {
        let view = ShapedContentView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let button = NSButton(frame: NSRect(x: 20, y: 260, width: 40, height: 20))
        view.addSubview(button)
        view.chromeDragRegions = [CGRect(x: 0, y: 250, width: 400, height: 50)]
        view.chromeDragExclusionRegions = [button.frame.insetBy(dx: -6, dy: -6)]

        XCTAssertTrue(view.hitTest(NSPoint(x: 30, y: 270)) === button,
                      "Traffic-light exclusions must remain clickable even inside a drag strip")
    }

    func testHitTestWithAlphaSamplerClicksThroughTransparentPixelsAndHitsOpaquePixels() throws {
        let view = ShapedContentView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        let child = NSView(frame: view.bounds)
        view.addSubview(child)

        // Build a 200×200 RGBA image where top half (topLeftY 0..<100, i.e.
        // AppKit bottom-left y 100..<200) has alpha=0 and bottom half has alpha=255.
        let width = 200
        let height = 200
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        for y in 100..<height {
            let rowStart = y * bytesPerRow
            for x in 0..<width {
                pixels[rowStart + x * 4 + 0] = 0x40
                pixels[rowStart + x * 4 + 1] = 0x80
                pixels[rowStart + x * 4 + 2] = 0xFF
                pixels[rowStart + x * 4 + 3] = 0xFF
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        let cgImage = try XCTUnwrap(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))

        view.alphaSampler = AlphaHitSampler(baseImage: cgImage, logicalSize: view.bounds.size)
        XCTAssertNotNil(view.alphaSampler)

        XCTAssertNil(
            view.hitTest(NSPoint(x: 100, y: 150)),
            "Transparent pixel in top half (bottom-left y=150) must return nil for click-through"
        )
        XCTAssertNotNil(
            view.hitTest(NSPoint(x: 100, y: 50)),
            "Opaque pixel in bottom half (bottom-left y=50) must resolve to the view hierarchy"
        )

        view.alphaSampler = nil
        XCTAssertNotNil(
            view.hitTest(NSPoint(x: 100, y: 150)),
            "Clearing alphaSampler must restore rectangular hit testing"
        )
    }

    func testAlphaSamplerOneWindowPixelRuleThresholdAndMaskImage() throws {
        let view = ShapedContentView(frame: NSRect(x: 0, y: 0, width: 200, height: 150))
        view.addSubview(NSView(frame: view.bounds))

        let width = 200
        let height = 150
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        for y in 0..<height {
            let alpha: UInt8
            if y < 50 {
                alpha = 15 // Below 16/255 threshold -> void / click-through
            } else if y < 100 {
                alpha = 16 // Threshold boundary -> window pixel
            } else {
                alpha = 80 // Translucent glass -> window pixel, opaque mask so text stays bright
            }
            for x in 0..<width {
                let offset = y * bytesPerRow + x * 4
                pixels[offset + 0] = alpha
                pixels[offset + 1] = alpha
                pixels[offset + 2] = alpha
                pixels[offset + 3] = alpha
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        let cgImage = try XCTUnwrap(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))

        let sampler = try XCTUnwrap(AlphaHitSampler(baseImage: cgImage, logicalSize: view.bounds.size))
        view.alphaSampler = sampler

        // Top band in image coords (topLeftY=25 => bottom-left y=125) has alpha=15: click-through.
        XCTAssertNil(view.hitTest(NSPoint(x: 100, y: 125)), "Alpha 15 (< 16) must pass hits through")
        // Threshold band (topLeftY=75 => bottom-left y=75) and translucent band (topLeftY=125 => y=25): clickable.
        XCTAssertNotNil(view.hitTest(NSPoint(x: 100, y: 75)), "Alpha 16 (== windowAlphaThreshold) must accept hits")
        XCTAssertNotNil(view.hitTest(NSPoint(x: 100, y: 25)), "Translucent glass (alpha 80) must accept hits")

        let maskImage = try XCTUnwrap(sampler.makeWindowMaskImage())
        let maskData = try XCTUnwrap(maskImage.dataProvider?.data as Data?)
        XCTAssertEqual(maskData[25 * bytesPerRow + 100 * 4 + 3], 0, "Alpha 15 must map to 0 in CALayer window mask")
        XCTAssertEqual(maskData[75 * bytesPerRow + 100 * 4 + 3], 255, "Alpha 16 must map to 255 in CALayer window mask")
        XCTAssertEqual(maskData[125 * bytesPerRow + 100 * 4 + 3], 255, "Translucent glass must map to 255 so child text stays opaque")
    }
}
