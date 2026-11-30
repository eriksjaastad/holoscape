import XCTest
import AppKit
@testable import Holoscape

/// Chrome v4 Task 5.3 — Component 1 invariants.
///
/// Pins the load-bearing ChromeHostView contracts:
/// - baseLayer.contents is the CGImage passed at init (Req 2.1).
/// - hitTest returns nil regardless of input (Req 2.5 — event
///   routing goes through ShapedContentView's sampler, never here).
/// - animatedLayersContainer is installed above baseLayer so every
///   animated sublayer composites on top (Req 10.4, Property 1).
///
/// Animation-layer install/diff/density paths are stubbed in PR #3
/// and covered by later PR tests (#10 / #13 / #18).
@MainActor
final class ChromeHostViewTests: XCTestCase {

    // MARK: - Fixture

    /// 16×16 solid-magenta RGBA CGImage. Enough for Equatable comparison
    /// without any file I/O — tests only need a unique reference to
    /// confirm the image assigned at init is the one we find on
    /// baseLayer.contents afterward.
    private func makeFixtureImage() -> CGImage {
        let width = 16
        let height = 16
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = 0xFF      // R
            pixels[i + 1] = 0x44  // G
            pixels[i + 2] = 0xCC  // B
            pixels[i + 3] = 0xFF  // A
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let data = Data(pixels)
        let provider = CGDataProvider(data: data as CFData)!
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
    }

    private func makeChrome(width: Int = 1000, height: Int = 700) -> ChromeDescriptor {
        ChromeDescriptor(
            mode: .baked,
            image: "test-chrome.png",
            width: width,
            height: height,
            interiorRect: SkinRect(x: 40, y: 60, width: Double(width - 80), height: Double(height - 120))
        )
    }

    private func makeFixtureNSImage() -> NSImage {
        NSImage(cgImage: makeFixtureImage(), size: NSSize(width: 16, height: 16))
    }

    // MARK: - Base layer

    func testBaseLayerContentsEqualsPassedImage() {
        let image = makeFixtureImage()
        let host = ChromeHostView(chrome: makeChrome(), baseImage: image, clock: nil)

        let contents = host._testBaseLayerContents
        XCTAssertNotNil(contents, "baseLayer.contents must be set at init")

        // Contents round-trip as CFTypeRef (Any); compare via identity.
        let storedImage = contents as! CGImage
        XCTAssertEqual(storedImage.width, image.width)
        XCTAssertEqual(storedImage.height, image.height)
    }

    // MARK: - Hit test

    func testHitTestReturnsNilForAllInputs() {
        let host = ChromeHostView(chrome: makeChrome(), baseImage: makeFixtureImage(), clock: nil)

        // Inside bounds, outside bounds, negative, non-integral — all nil.
        XCTAssertNil(host.hitTest(NSPoint(x: 0, y: 0)))
        XCTAssertNil(host.hitTest(NSPoint(x: 500, y: 350)))
        XCTAssertNil(host.hitTest(NSPoint(x: 999, y: 699)))
        XCTAssertNil(host.hitTest(NSPoint(x: -50, y: -50)))
        XCTAssertNil(host.hitTest(NSPoint(x: 10_000, y: 10_000)))
        XCTAssertNil(host.hitTest(NSPoint(x: 123.456, y: 456.789)))
    }

    // MARK: - Sublayer z-order

    func testAnimatedContainerIsSiblingAboveBase() {
        let host = ChromeHostView(chrome: makeChrome(), baseImage: makeFixtureImage(), clock: nil)

        let sublayers = host._testSublayerOrder ?? []
        XCTAssertGreaterThanOrEqual(sublayers.count, 2,
            "host.layer must have baseLayer + animatedLayersContainer")

        let baseIndex = sublayers.firstIndex(of: host._testBaseLayer)
        let animatedIndex = sublayers.firstIndex(of: host._testAnimatedLayersContainer)

        XCTAssertNotNil(baseIndex, "baseLayer must be a sublayer of host.layer")
        XCTAssertNotNil(animatedIndex, "animatedLayersContainer must be a sublayer of host.layer")

        // CALayer.sublayers is z-ordered from bottom to top, so a
        // higher index means composited above.
        XCTAssertLessThan(baseIndex!, animatedIndex!,
            "animatedLayersContainer must composite above baseLayer (Req 10.4)")
    }

    func testAnimatedContainerStartsEmpty() {
        let host = ChromeHostView(chrome: makeChrome(), baseImage: makeFixtureImage(), clock: nil)
        let container = host._testAnimatedLayersContainer
        XCTAssertTrue(container.sublayers?.isEmpty ?? true,
            "animatedLayersContainer must be empty in PR #3 — first renderer installs in PR #10")
    }

    func testRenderersStartsEmpty() {
        let host = ChromeHostView(chrome: makeChrome(), baseImage: makeFixtureImage(), clock: nil)
        XCTAssertTrue(host.renderers.isEmpty,
            "renderers starts empty until PR #10 installs the first conforming type")
    }

    func testSpriteAnimationRendererReceivesLoadedSheetImage() {
        let sheet = makeFixtureNSImage()
        var chrome = makeChrome()
        chrome.animations = [makeSpriteDescriptor(id: "sprite", sheet: "assets/sprite-sheet.png")]
        let host = ChromeHostView(
            chrome: chrome,
            baseImage: makeFixtureImage(),
            clock: nil,
            animationImages: ["assets/sprite-sheet.png": sheet]
        )

        host.installAnimatedLayers(chrome.animations!)

        let renderer = host.renderers.first as? SpriteAnimLayerRenderer
        XCTAssertNotNil(renderer, "sprite descriptors should install a sprite renderer")
        XCTAssertNotNil(renderer?.layer.contents,
            "sprite animation renderer must receive the already-loaded sheet image instead of installing an empty layer")
    }

    func testParticleAnimationRendererReceivesLoadedCustomImageAndSwapsOnDiff() {
        let spark = makeSizedNSImage(width: 24, height: 24)
        let ember = makeSizedNSImage(width: 28, height: 28)
        var chrome = makeChrome()
        chrome.animations = [makeParticleDescriptor(id: "p", image: "assets/spark.png")]
        let host = ChromeHostView(
            chrome: chrome,
            baseImage: makeFixtureImage(),
            clock: nil,
            animationImages: [
                "assets/spark.png": spark,
                "assets/ember.png": ember
            ]
        )

        host.installAnimatedLayers(chrome.animations!)
        let initialCell = (host.renderers.first as? ParticleLayerRenderer)?
            .layer
            .value(forKey: "emitterCells") as? [CAEmitterCell]
        let initialCG = initialCell?.first?.contents as! CGImage
        XCTAssertEqual(initialCG.width, 24)

        host.diffAnimatedLayers([makeParticleDescriptor(id: "p", image: "assets/ember.png")])
        let updatedCell = (host.renderers.first as? ParticleLayerRenderer)?
            .layer
            .value(forKey: "emitterCells") as? [CAEmitterCell]
        let updatedCG = updatedCell?.first?.contents as! CGImage
        XCTAssertEqual(updatedCG.width, 28,
            "hot-reloading particle image path must resolve the updated sprite from animationImages")
    }

    // MARK: - NSView overrides

    func testIsFlippedTrue() {
        let host = ChromeHostView(chrome: makeChrome(), baseImage: makeFixtureImage(), clock: nil)
        XCTAssertTrue(host.isFlipped,
            "Top-left origin matches chrome-image coords so SkinRect values apply without per-layer y-flip")
    }

    func testDoesNotAcceptFirstResponder() {
        let host = ChromeHostView(chrome: makeChrome(), baseImage: makeFixtureImage(), clock: nil)
        XCTAssertFalse(host.acceptsFirstResponder,
            "ChromeHostView is decorative — focus belongs to interior subviews")
    }

    // MARK: - updateBaseImage

    func testUpdateBaseImageReplacesContents() {
        let first = makeFixtureImage()
        let host = ChromeHostView(chrome: makeChrome(), baseImage: first, clock: nil)

        // Build a second image with a different byte pattern so we can
        // confirm the swap. 8×8 instead of 16×16 — different dimensions
        // make the "has it actually changed" check trivial.
        let second: CGImage = {
            let w = 8, h = 8
            let bytesPerRow = w * 4
            var pixels = [UInt8](repeating: 0, count: bytesPerRow * h)
            for i in stride(from: 0, to: pixels.count, by: 4) {
                pixels[i] = 0x11; pixels[i + 1] = 0x22; pixels[i + 2] = 0x33; pixels[i + 3] = 0xFF
            }
            let data = Data(pixels)
            return CGImage(
                width: w, height: h,
                bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: CGDataProvider(data: data as CFData)!,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent
            )!
        }()

        host.updateBaseImage(second)
        let contentsAfter = host._testBaseLayerContents as! CGImage
        XCTAssertEqual(contentsAfter.width, 8, "updateBaseImage must swap the image on baseLayer")
        XCTAssertEqual(contentsAfter.height, 8)
    }

    // MARK: - Layout

    // MARK: - Density mode transitions (Task 25.2)

    func testDensityOffTearsDownRenderers() {
        var chrome = makeChrome()
        chrome.animations = [makeParticleDescriptor(id: "p")]
        let host = ChromeHostView(chrome: chrome, baseImage: makeFixtureImage(), clock: nil)
        host.installAnimatedLayers(chrome.animations!)
        XCTAssertEqual(host.renderers.count, 1)

        host.setDensityMode(.off)
        XCTAssertEqual(host.renderers.count, 0,
            ".off must uninstall every renderer (Req 15.4)")
    }

    func testDensityFullReinstallsFromOff() {
        var chrome = makeChrome()
        chrome.animations = [makeParticleDescriptor(id: "p")]
        let host = ChromeHostView(chrome: chrome, baseImage: makeFixtureImage(), clock: nil)
        host.installAnimatedLayers(chrome.animations!)
        host.setDensityMode(.off)
        XCTAssertEqual(host.renderers.count, 0)

        host.setDensityMode(.full)
        XCTAssertEqual(host.renderers.count, 1,
            ".full after .off must reinstall renderers from chrome.animations (Req 15.9)")
    }

    // MARK: - Hot reload diff

    func testDiffAnimatedLayersAddsUpdatesAndRemovesByStableID() {
        var chrome = makeChrome()
        chrome.animations = [
            makeParticleDescriptor(id: "keep", birthRate: 10, z: 1),
            makeParticleDescriptor(id: "remove", birthRate: 20, z: 2)
        ]
        let host = ChromeHostView(chrome: chrome, baseImage: makeFixtureImage(), clock: nil)
        host.installAnimatedLayers(chrome.animations!)

        host.diffAnimatedLayers([
            makeParticleDescriptor(id: "keep", birthRate: 99, z: 1),
            makeParticleDescriptor(id: "add", birthRate: 30, z: 3)
        ])

        XCTAssertEqual(host.renderers.map(\.id), ["keep", "add"],
            "hot reload must preserve matching ids, install new ids, and uninstall missing ids")
        XCTAssertEqual(host._testAnimatedLayersContainer.sublayers?.count, 2)

        let keptLayer = host.renderers.first { $0.id == "keep" }!.layer as! CAEmitterLayer
        XCTAssertEqual(keptLayer.emitterCells?.first?.birthRate, 99,
            "matching ids must update renderer params in place")
    }

    func testDiffAnimatedLayersRefreshesChromeDescriptorForDensityReinstall() {
        var chrome = makeChrome()
        chrome.animations = [makeParticleDescriptor(id: "old", birthRate: 10)]
        let host = ChromeHostView(chrome: chrome, baseImage: makeFixtureImage(), clock: nil)
        host.installAnimatedLayers(chrome.animations!)

        host.diffAnimatedLayers([makeParticleDescriptor(id: "new", birthRate: 30)])
        host.setDensityMode(.off)
        host.setDensityMode(.full)

        XCTAssertEqual(host.renderers.map(\.id), ["new"],
            ".full after .off must reinstall from the hot-reloaded descriptor, not stale init chrome")
    }

    func testDiffAnimatedLayersKeepsClockSubscriptionsExact() {
        var chrome = makeChrome()
        chrome.animations = [makeParticleDescriptor(id: "old")]
        let clock = SharedAnimationClock()
        let host = ChromeHostView(chrome: chrome, baseImage: makeFixtureImage(), clock: clock)
        host.installAnimatedLayers(chrome.animations!)
        XCTAssertEqual(clock._testLiveSubscriberCount, 1)

        host.diffAnimatedLayers([
            makeParticleDescriptor(id: "old", birthRate: 42),
            makeParticleDescriptor(id: "new", birthRate: 11)
        ])
        XCTAssertEqual(clock._testLiveSubscriberCount, 2,
            "new renderers must subscribe while preserved renderers must not double-subscribe")

        host.diffAnimatedLayers([makeParticleDescriptor(id: "new", birthRate: 12)])
        XCTAssertEqual(clock._testLiveSubscriberCount, 1,
            "removed renderers must unsubscribe during hot reload")
    }

    // MARK: - Mask

    func testContainerMaskInstalledAtInit() {
        let host = ChromeHostView(chrome: makeChrome(), baseImage: makeFixtureImage(), clock: nil)
        XCTAssertNotNil(host._testAnimatedLayersContainer.mask,
            "animatedLayersContainer.mask must be set from Base_Layer at init (Property 7)")
    }

    func testUpdateBaseImageRebuildsMask() {
        let host = ChromeHostView(chrome: makeChrome(), baseImage: makeFixtureImage(), clock: nil)
        let firstMask = host._testAnimatedLayersContainer.mask
        let newImage = makeFixtureImage()  // different CGImage reference
        host.updateBaseImage(newImage)
        let secondMask = host._testAnimatedLayersContainer.mask
        XCTAssertNotNil(secondMask)
        // Mask should be rebuilt (reference identity changes) OR
        // mask.contents changes. Either way, it's a fresh install.
        XCTAssertFalse(firstMask === secondMask && (firstMask?.contents as AnyObject) === (secondMask?.contents as AnyObject),
            "updateBaseImage must rebuild the container mask")
    }

    // MARK: - Test helpers

    private func makeSizedNSImage(width: Int, height: Int) -> NSImage {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: width * 4,
            bitsPerPixel: 32
        )!
        let image = NSImage(size: NSSize(width: width, height: height))
        image.addRepresentation(rep)
        return image
    }

    private func makeParticleDescriptor(
        id: String,
        birthRate: Double = 10,
        z: Int = 1,
        image: String? = nil
    ) -> ChromeAnimationLayer {
        ChromeAnimationLayer(
            id: id,
            kind: .particle,
            rect: SkinRect(x: 0, y: 0, width: 100, height: 100),
            z: z,
            params: ChromeAnimationLayer.Params(
                particle: ParticleParams(
                    birthRate: birthRate, lifetime: 2,
                    velocity: 20, emissionAngle: 0, emissionRange: 0,
                    color: "#ffffff", scale: 0.5,
                    image: image
                )
            )
        )
    }

    private func makeSpriteDescriptor(
        id: String,
        sheet: String,
        z: Int = 1
    ) -> ChromeAnimationLayer {
        ChromeAnimationLayer(
            id: id,
            kind: .spriteAnim,
            rect: SkinRect(x: 0, y: 0, width: 100, height: 100),
            z: z,
            params: ChromeAnimationLayer.Params(
                spriteAnim: SpriteAnimParams(
                    sheet: sheet,
                    gridRows: 2,
                    gridCols: 2,
                    frameCount: 4,
                    fps: 8,
                    loop: .loop
                )
            )
        )
    }

    func testLayoutKeepsSublayerFramesInSync() {
        let host = ChromeHostView(chrome: makeChrome(width: 1000, height: 700), baseImage: makeFixtureImage(), clock: nil)
        // Resize the host — sublayer frames must follow.
        host.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        host.layout()
        XCTAssertEqual(host._testBaseLayer.frame, NSRect(x: 0, y: 0, width: 800, height: 600))
        XCTAssertEqual(host._testAnimatedLayersContainer.frame, NSRect(x: 0, y: 0, width: 800, height: 600))
    }
}
