import XCTest
import AppKit
import ImageIO
import QuartzCore
@testable import Holoscape

@MainActor
final class FuturisticSkinsIntegrationTests: XCTestCase {
    private struct FreeformSkinSpec {
        let name: String
        let expectedWidth: Int
        let expectedHeight: Int
        let expectedMinVoidRatio: Double
        let expectedHasComposerIsland: Bool
        let expectedParticleImageKey: String
        let expectedSpriteSheetKey: String
        let expectedGlowID: String
        let expectedLeds: [(id: String, count: Int)]
        let expectedAnimationIDs: Set<String>
        let expectedDragCount: Int
        var expectedMinDragAlpha: UInt8 = 200
        var expectedParticleCount: Int = 2
        var expectedParticlePhysics: (id: String, yAcceleration: CGFloat, scaleSpeed: CGFloat)? = nil
        let transparentVoidPoints: [NSPoint]   // top-left logical coords
        let smokedGlassPoints: [NSPoint]       // top-left logical coords inside translucent bays
        let solidHullPoints: [NSPoint]         // top-left logical coords on solid bezel/dock/frame
    }

    private let specs: [FreeformSkinSpec] = [
        FreeformSkinSpec(
            name: "OrbitalHUD",
            expectedWidth: 1080,
            expectedHeight: 800,
            expectedMinVoidRatio: 0.25,
            expectedHasComposerIsland: true,
            expectedParticleImageKey: "assets/plasma-spark.png",
            expectedSpriteSheetKey: "assets/orbital-radar.png",
            expectedGlowID: "violet-wing-bloom",
            expectedLeds: [("wing-telemetry-leds", 14)],
            expectedAnimationIDs: [
                "header-holo-scanlines",
                "violet-wing-bloom",
                "underside-thruster-glow",
                "orbital-radar-sweep",
                "wing-telemetry-leds",
                "plasma-star-drift",
                "left-crest-sparks",
            ],
            expectedDragCount: 4,
            transparentVoidPoints: [
                NSPoint(x: 120, y: 48),   // open space above left Moon pod
                NSPoint(x: 120, y: 750),  // open space below left Moon pod
                NSPoint(x: 300, y: 400),  // open space gap between Moon and Planet
                NSPoint(x: 380, y: 320),  // upper-left crescent void inside Planet ring
                NSPoint(x: 380, y: 480),  // lower-left crescent void inside Planet ring
                NSPoint(x: 980, y: 290),  // upper-right crescent void inside Planet ring
                NSPoint(x: 980, y: 490),  // lower-right crescent void inside Planet ring
                NSPoint(x: 430, y: 620),  // bottom-left crescent void beside composer
                NSPoint(x: 940, y: 620),  // bottom-right crescent void beside composer
            ],
            smokedGlassPoints: [
                NSPoint(x: 152, y: 400),  // Moon channels bay
                NSPoint(x: 684, y: 344),  // Planet screen bay
                NSPoint(x: 684, y: 608),  // Planet composer capsule
            ],
            solidHullPoints: [
                NSPoint(x: 564, y: 90),   // windowControlsDock center
                NSPoint(x: 719, y: 106),  // upper helm pod center
                NSPoint(x: 561, y: 125),  // helm left shoulder
                NSPoint(x: 684, y: 716),  // lower thruster chin pod
                NSPoint(x: 154, y: 104),  // Moon top crown solid handle
                NSPoint(x: 684, y: 32),   // Planet north gyro ring
                NSPoint(x: 1052, y: 400), // Planet east gyro ring
            ]
        ),
        FreeformSkinSpec(
            name: "SynapseWeb",
            expectedWidth: 1080,
            expectedHeight: 760,
            expectedMinVoidRatio: 0.35,
            expectedHasComposerIsland: true,
            expectedParticleImageKey: "assets/synapse-spore.png",
            expectedSpriteSheetKey: "assets/synapse-pulse.png",
            expectedGlowID: "pulse-chamber-glow",
            expectedLeds: [("synapse-ganglion-leds", 12)],
            expectedAnimationIDs: [
                "pulse-chamber-glow",
                "neural-crest-scanlines",
                "ventral-axon-bloom",
                "synapse-pulse",
                "synapse-ganglion-leds",
                "spore-canopy-drift",
                "left-crown-spores",
                "ventral-spores",
            ],
            expectedDragCount: 2,
            expectedParticleCount: 3,
            expectedParticlePhysics: (id: "spore-canopy-drift", yAcceleration: -8.0, scaleSpeed: -0.06),
            transparentVoidPoints: [
                NSPoint(x: 150, y: 710),  // wide open space below channels pod
                NSPoint(x: 336, y: 100),  // upper chasm between channels and screen
                NSPoint(x: 336, y: 320),  // mid chasm clear of ganglion orbs
                NSPoint(x: 600, y: 556),  // horizontal air chasm above detached composer (left)
                NSPoint(x: 780, y: 556),  // horizontal air chasm above detached composer (right)
                NSPoint(x: 1046, y: 540), // bottom-right open sky
                NSPoint(x: 290, y: 20),   // open cleft between crown bar and top brow
            ],
            smokedGlassPoints: [
                NSPoint(x: 150, y: 290),  // channels smoked glass pod
                NSPoint(x: 706, y: 296),  // screen smoked glass pod
                NSPoint(x: 694, y: 660),  // detached ventral composer pod
            ],
            solidHullPoints: [
                NSPoint(x: 492, y: 34),   // windowControlsDock center
                NSPoint(x: 748, y: 33),   // detached top neural brow strip
                NSPoint(x: 151, y: 38),   // detached left crown bar
            ]
        ),
        FreeformSkinSpec(
            name: "ChronoCore",
            expectedWidth: 1080,
            expectedHeight: 760,
            expectedMinVoidRatio: 0.25,
            expectedHasComposerIsland: true,
            expectedParticleImageKey: "assets/ion-ember.png",
            expectedSpriteSheetKey: "assets/chrono-core-ring.png",
            expectedGlowID: "core-chamber-glow",
            expectedLeds: [("reactor-phased-leds", 16)],
            expectedAnimationIDs: [
                "core-chamber-glow",
                "manifold-scanlines",
                "reactor-undershine",
                "chrono-core-ring",
                "reactor-phased-leds",
                "ion-embers-top",
                "ion-embers-bottom",
            ],
            expectedDragCount: 4,
            transparentVoidPoints: [
                NSPoint(x: 388, y: 60),   // top split gap between Left C and Right C
                NSPoint(x: 388, y: 700),  // bottom split gap between Left C and Right C
                NSPoint(x: 388, y: 220),  // upper central chasm above floating reactor
                NSPoint(x: 388, y: 540),  // lower central chasm below floating reactor
                NSPoint(x: 238, y: 78),   // left C-ring shoulder skeleton cutout
                NSPoint(x: 1021, y: 286), // right C-ring upper flank skeleton cutout
                NSPoint(x: 635, y: 699),  // bottom escapement skeleton cutout
            ],
            smokedGlassPoints: [
                NSPoint(x: 176, y: 380),  // Left C channels glass bay
                NSPoint(x: 734, y: 318),  // Right C screen glass bay
                NSPoint(x: 722, y: 596),  // Right C composer glass bay
            ],
            solidHullPoints: [
                NSPoint(x: 548, y: 66),   // windowControlsDock center
                NSPoint(x: 466, y: 67),   // Right C inner top brow grip
                NSPoint(x: 674, y: 72),   // Right C LED bezel grip
                NSPoint(x: 324, y: 64),   // Left C inner top brow grip
                NSPoint(x: 640, y: 670),  // Right C ventral grip
                NSPoint(x: 388, y: 318),  // suspended central reactor ring armor
            ]
        ),
        FreeformSkinSpec(
            name: "AetherGlyph",
            expectedWidth: 1080,
            expectedHeight: 760,
            expectedMinVoidRatio: 0.25,
            expectedHasComposerIsland: true,
            expectedParticleImageKey: "assets/rune-glyph.png",
            expectedSpriteSheetKey: "assets/aether-medallion.png",
            expectedGlowID: "medallion-amber-bloom",
            expectedLeds: [("rune-telemetry-leds", 10)],
            expectedAnimationIDs: [
                "medallion-amber-bloom",
                "crown-teal-bloom",
                "astral-keel-glow",
                "keel-holo-scanlines",
                "aether-medallion",
                "rune-telemetry-leds",
                "crown-glyph-sparks",
                "left-halo-runes",
            ],
            expectedDragCount: 4,
            expectedParticlePhysics: (id: "crown-glyph-sparks", yAcceleration: -4.0, scaleSpeed: -0.05),
            transparentVoidPoints: [
                NSPoint(x: 40, y: 40),
                NSPoint(x: 1040, y: 40),
                NSPoint(x: 40, y: 720),
                NSPoint(x: 1040, y: 720),
                NSPoint(x: 72, y: 236),
                NSPoint(x: 72, y: 424),
                NSPoint(x: 750, y: 330),
                NSPoint(x: 430, y: 585),
            ],
            smokedGlassPoints: [
                NSPoint(x: 400, y: 320),  // screen prism bay
                NSPoint(x: 112, y: 330),  // screen left chevron
                NSPoint(x: 912, y: 380),  // right-docked channels octagon
                NSPoint(x: 434, y: 657),  // detached lower diamond composer
            ],
            solidHullPoints: [
                NSPoint(x: 253, y: 42),   // windowControlsDock center
                NSPoint(x: 432, y: 38),   // top crown astrolabe frame
            ]
        ),
        FreeformSkinSpec(
            name: "ValkyrieDeck",
            expectedWidth: 1120,
            expectedHeight: 640,
            expectedMinVoidRatio: 0.25,
            expectedHasComposerIsland: true,
            expectedParticleImageKey: "assets/delta-spark.png",
            expectedSpriteSheetKey: "assets/horizon-pitch-ladder.png",
            expectedGlowID: "wing-cyan-bloom",
            expectedLeds: [
                ("wingtip-chevron-leds-left", 10),
                ("wingtip-chevron-leds-right", 10),
            ],
            expectedAnimationIDs: [
                "visor-hud-scanlines",
                "afterburner-amber-bloom",
                "wing-cyan-bloom",
                "horizon-pitch-ladder",
                "wingtip-chevron-leds-left",
                "wingtip-chevron-leds-right",
                "cockpit-wing-sparks",
                "afterburner-sparks",
            ],
            expectedDragCount: 5,
            expectedMinDragAlpha: 56,
            expectedParticlePhysics: (id: "cockpit-wing-sparks", yAcceleration: -3.0, scaleSpeed: -0.05),
            transparentVoidPoints: [
                NSPoint(x: 90, y: 246),
                NSPoint(x: 80, y: 510),
                NSPoint(x: 1060, y: 520),
                NSPoint(x: 318, y: 12),
                NSPoint(x: 640, y: 12),
                NSPoint(x: 732, y: 280),
                NSPoint(x: 720, y: 420),
                NSPoint(x: 500, y: 504),
            ],
            smokedGlassPoints: [
                NSPoint(x: 440, y: 260),  // trapezoidal visor screen
                NSPoint(x: 900, y: 280),  // right-wing channels pod
                NSPoint(x: 500, y: 572),  // detached floating composer bar
            ],
            solidHullPoints: [
                NSPoint(x: 253, y: 34),   // windowControlsDock center
                NSPoint(x: 478, y: 36),   // upper HUD visor brow
            ]
        ),
    ]

    private static var cachedSkins: [String: LoadedSkin] = [:]

    override class func tearDown() {
        MainActor.assumeIsolated {
            cachedSkins.removeAll()
        }
        super.tearDown()
    }

    private func sharedLoadedSkin(named name: String, engine: SkinEngine) throws -> LoadedSkin {
        if let cached = Self.cachedSkins[name] {
            return cached
        }
        let loaded = try engine.loadComposite(named: name)
        Self.cachedSkins[name] = loaded
        return loaded
    }

    func testBundledDiscoveryLoadsValidatesAndPreloadsFreeformSkins() throws {
        let engine = SkinEngine()
        let available = Set(engine.availableSkins())
        let catalog = engine.availableSkinCatalog()

        for spec in specs {
            XCTAssertTrue(available.contains(spec.name), "\(spec.name) missing from availableSkins()")
            let entry = catalog.first { $0.identifier == spec.name }
            XCTAssertEqual(entry?.source, .bundled, "\(spec.name) should register as bundled")

            let loaded = try sharedLoadedSkin(named: spec.name, engine: engine)
            let chrome = try XCTUnwrap(loaded.chrome, "\(spec.name) must decode chrome descriptor")
            let baseImage = try XCTUnwrap(loaded.baseImage, "\(spec.name) must decode 2x base chrome PNG")
            let layout = try XCTUnwrap(loaded.layout, "\(spec.name) must decode layout descriptor")
            let validation = try XCTUnwrap(loaded.chromeValidation)

            XCTAssertEqual(chrome.mode, .baked)
            XCTAssertEqual(chrome.width, spec.expectedWidth)
            XCTAssertEqual(chrome.height, spec.expectedHeight)
            XCTAssertEqual(baseImage.width, spec.expectedWidth * 2)
            XCTAssertEqual(baseImage.height, spec.expectedHeight * 2)
            XCTAssertTrue(validation.valid, "\(spec.name) chrome failed validation: \(validation.warningReason ?? "unknown")")
            XCTAssertNil(validation.warningReason, "\(spec.name) reported unexpected warningReason")
            XCTAssertTrue(validation.disabledAnimationIDs.isEmpty, "\(spec.name) disabled animations: \(validation.disabledAnimationIDs)")

            // Translucent smoked-glass contract uses 8-digit hex alpha (< 1.0) on window background
            let windowBg = try XCTUnwrap(loaded.manifest?.windowBackground)
            XCTAssertEqual(windowBg.count, 9, "\(spec.name) windowBackground must declare 8-digit hex alpha (got \(windowBg))")

            let skinDir = try XCTUnwrap(Bundle.module.url(forResource: "Skins/\(spec.name)", withExtension: nil))
            let opaqueURL = skinDir.appendingPathComponent("assets/chrome-opaque@2x.png")
            let opaqueImage = try XCTUnwrap(CGImageSourceCreateWithURL(opaqueURL as CFURL, nil).flatMap {
                CGImageSourceCreateImageAtIndex($0, 0, nil)
            }, "\(spec.name) chrome-opaque@2x.png must decode")
            XCTAssertEqual(opaqueImage.width, spec.expectedWidth * 2)
            XCTAssertEqual(opaqueImage.height, spec.expectedHeight * 2)

            let islands = try XCTUnwrap(layout.islands, "\(spec.name) must declare layout.islands")
            XCTAssertNil(layout.channelVessel, "\(spec.name) freeform skin must omit channelVessel")
            XCTAssertNil(layout.screenVessel, "\(spec.name) freeform skin must omit screenVessel")
            XCTAssertNil(layout.seam, "\(spec.name) freeform skin must omit seam")
            XCTAssertNil(layout.vesselGap, "\(spec.name) freeform skin must omit vesselGap")

            let chromeBounds = CGRect(x: 0, y: 0, width: chrome.width, height: chrome.height)
            let interior = cgRect(chrome.interiorRect)
            XCTAssertTrue(chromeBounds.contains(interior))

            let channelsRect = cgRect(islands.channels.rect)
            let screenRect = cgRect(islands.screen.rect)
            XCTAssertGreaterThanOrEqual(channelsRect.width, 220)
            XCTAssertGreaterThanOrEqual(screenRect.width, 480)
            XCTAssertEqual(islands.composer != nil, spec.expectedHasComposerIsland)

            var declaredIslands: [IslandDescriptor] = [islands.channels, islands.screen]
            var declaredIslandRects = [channelsRect, screenRect]
            if let composer = islands.composer {
                let composerRect = cgRect(composer.rect)
                XCTAssertGreaterThanOrEqual(composerRect.height, 104)
                let pad = composer.padding ?? SkinLayoutInsets(top: 0, right: 0, bottom: 0, left: 0)
                XCTAssertGreaterThanOrEqual(
                    composerRect.height - pad.top - pad.bottom,
                    96,
                    "\(spec.name) composer content height must stay >= 96pt for input + mode controls"
                )
                declaredIslands.append(composer)
                declaredIslandRects.append(composerRect)
            }
            if let tabs = islands.tabs {
                declaredIslands.append(tabs)
                declaredIslandRects.append(cgRect(tabs.rect))
            }

            let unionBBox = declaredIslandRects.dropFirst().reduce(declaredIslandRects[0]) { $0.union($1) }
            XCTAssertLessThanOrEqual(abs(unionBBox.minX - interior.minX), 2.0)
            XCTAssertLessThanOrEqual(abs(unionBBox.minY - interior.minY), 2.0)
            XCTAssertLessThanOrEqual(abs(unionBBox.maxX - interior.maxX), 2.0)
            XCTAssertLessThanOrEqual(abs(unionBBox.maxY - interior.maxY), 2.0)

            let dockRect = cgRect(try XCTUnwrap(layout.windowControlsDock))
            XCTAssertTrue(chromeBounds.contains(dockRect))
            for island in declaredIslands {
                let islandRect = cgRect(island.rect)
                XCTAssertTrue(chromeBounds.contains(islandRect), "\(spec.name) island \(islandRect) exceeds chromeBounds")
                XCTAssertTrue(interior.contains(islandRect), "\(spec.name) island \(islandRect) escapes interiorRect")
                XCTAssertFalse(dockRect.intersects(islandRect), "\(spec.name) traffic lights intersect island \(islandRect)")
                if let clip = FreeformIslandView.buildLocalClipPath(for: island) {
                    let pad = island.padding ?? SkinLayoutInsets(top: 0, right: 0, bottom: 0, left: 0)
                    let insetCorners = [
                        CGPoint(x: pad.left, y: pad.top),
                        CGPoint(x: island.rect.width - pad.right, y: pad.top),
                        CGPoint(x: pad.left, y: island.rect.height - pad.bottom),
                        CGPoint(x: island.rect.width - pad.right, y: island.rect.height - pad.bottom),
                    ]
                    for corner in insetCorners {
                        XCTAssertTrue(
                            clip.contains(corner, using: .evenOdd),
                            "\(spec.name) island \(island.rect) content corner \(corner) clipped by island shape"
                        )
                    }
                }
            }

            let dragRects = try XCTUnwrap(layout.dragRects)
            XCTAssertEqual(dragRects.count, spec.expectedDragCount)
            for dragRect in dragRects {
                let dragCG = cgRect(dragRect)
                XCTAssertTrue(chromeBounds.contains(dragCG))
                XCTAssertFalse(dragCG.intersects(dockRect), "\(spec.name) dragRect intersects windowControlsDock")
                let dragCenter = CGPoint(x: dragCG.midX, y: dragCG.midY)
                for island in declaredIslands {
                    if let polygons = island.path, !polygons.isEmpty,
                       let clip = FreeformIslandView.buildLocalClipPath(for: island) {
                        let localCenter = CGPoint(x: dragCenter.x - island.rect.x, y: dragCenter.y - island.rect.y)
                        XCTAssertFalse(clip.contains(localCenter, using: .evenOdd), "\(spec.name) dragRect center \(dragCenter) falls inside clipped island")
                    } else {
                        XCTAssertFalse(dragCG.intersects(cgRect(island.rect)), "\(spec.name) dragRect \(dragCG) intersects island \(island.rect)")
                    }
                }
            }

            let animations = try XCTUnwrap(chrome.animations)
            XCTAssertEqual(Set(animations.map(\.id)), spec.expectedAnimationIDs)
            for anim in animations {
                XCTAssertTrue(chromeBounds.contains(cgRect(anim.rect)), "\(spec.name) animation \(anim.id) outside bounds")
            }

            XCTAssertNotNil(loaded.images[spec.expectedParticleImageKey], "\(spec.name) must preload custom particle sprite")
            XCTAssertNotNil(loaded.images[spec.expectedSpriteSheetKey], "\(spec.name) must preload sprite sheet")

            let rowStates = loaded.manifest?.surfaces?[SurfaceKey.sidebarRowNormal.rawValue]?.states ?? []
            for requiredState in ["running", "needs-approval", "error", "stale"] {
                XCTAssertTrue(rowStates.contains { $0.name == requiredState }, "\(spec.name) missing state \(requiredState)")
            }
        }
    }

    func testTransparentVoidsClickThroughWhileSmokedGlassAndSolidHullHitTest() throws {
        let engine = SkinEngine()
        for spec in specs {
            let loaded = try sharedLoadedSkin(named: spec.name, engine: engine)
            let baseImage = try XCTUnwrap(loaded.baseImage)
            let layout = try XCTUnwrap(loaded.layout)
            let logicalSize = CGSize(width: spec.expectedWidth, height: spec.expectedHeight)
            let sampler = try XCTUnwrap(AlphaHitSampler(baseImage: baseImage, logicalSize: logicalSize))
            XCTAssertEqual(sampler.alphaThreshold, AlphaHitSampler.windowAlphaThreshold)

            var zeroAlphaCount = 0
            for alpha in sampler.alphaBytes where alpha == 0 {
                zeroAlphaCount += 1
            }
            let voidRatio = Double(zeroAlphaCount) / Double(sampler.alphaBytes.count)
            XCTAssertGreaterThanOrEqual(
                voidRatio,
                spec.expectedMinVoidRatio,
                "\(spec.name) transparent void ratio \(voidRatio) below \(spec.expectedMinVoidRatio)"
            )

            for pt in spec.transparentVoidPoints {
                let alpha = pixelAlpha(in: baseImage, x: Int(pt.x * 2), y: Int(pt.y * 2))
                XCTAssertLessThan(alpha, AlphaHitSampler.windowAlphaThreshold, "\(spec.name) void at \(pt) should be < threshold (got \(alpha))")
                let appKitPt = NSPoint(x: pt.x, y: CGFloat(spec.expectedHeight) - pt.y)
                XCTAssertFalse(sampler.contains(appKitPt), "\(spec.name) void at \(pt) must click through")
            }

            for pt in spec.smokedGlassPoints {
                let alpha = pixelAlpha(in: baseImage, x: Int(pt.x * 2), y: Int(pt.y * 2))
                XCTAssertGreaterThanOrEqual(alpha, AlphaHitSampler.windowAlphaThreshold, "\(spec.name) smoked glass at \(pt) below window threshold (got \(alpha))")
                XCTAssertLessThanOrEqual(alpha, 215, "\(spec.name) smoked glass at \(pt) should remain translucent (got \(alpha))")
                let appKitPt = NSPoint(x: pt.x, y: CGFloat(spec.expectedHeight) - pt.y)
                XCTAssertTrue(sampler.contains(appKitPt), "\(spec.name) smoked glass at \(pt) must remain clickable")
            }

            for pt in spec.solidHullPoints {
                let alpha = pixelAlpha(in: baseImage, x: Int(pt.x * 2), y: Int(pt.y * 2))
                XCTAssertGreaterThanOrEqual(alpha, 200, "\(spec.name) solid hull at \(pt) should stay >= 200 (got \(alpha))")
                let appKitPt = NSPoint(x: pt.x, y: CGFloat(spec.expectedHeight) - pt.y)
                XCTAssertTrue(sampler.contains(appKitPt), "\(spec.name) solid point at \(pt) must hit-test")
            }

            if let dock = layout.windowControlsDock {
                let dockCenter = NSPoint(x: dock.x + dock.width / 2, y: dock.y + dock.height / 2)
                XCTAssertGreaterThanOrEqual(pixelAlpha(in: baseImage, x: Int(dockCenter.x * 2), y: Int(dockCenter.y * 2)), 200)
            }
            for dragRect in layout.dragRects ?? [] {
                let center = NSPoint(x: dragRect.x + dragRect.width / 2, y: dragRect.y + dragRect.height / 2)
                XCTAssertGreaterThanOrEqual(
                    pixelAlpha(in: baseImage, x: Int(center.x * 2), y: Int(center.y * 2)),
                    spec.expectedMinDragAlpha,
                    "\(spec.name) dragRect center \(center) must rest on clickable hull >= \(spec.expectedMinDragAlpha)"
                )
            }
        }
    }

    func testMainWindowControllerAppliesFreeformIslandsTrafficLightsAndRenderers() throws {
        for spec in specs {
            let controller = try makeController(skinName: spec.name)
            defer { controller.window.close() }

            controller.window.contentView?.layoutSubtreeIfNeeded()
            let shapedRoot = try XCTUnwrap(controller.window.contentView as? ShapedContentView)
            XCTAssertNotNil(shapedRoot.alphaSampler, "\(spec.name) must install AlphaHitSampler")

            for cutout in spec.transparentVoidPoints {
                let appKitPt = NSPoint(x: cutout.x, y: CGFloat(spec.expectedHeight) - cutout.y)
                XCTAssertNil(shapedRoot.hitTest(appKitPt), "\(spec.name) void \(cutout) must click through ShapedContentView")
            }
            for glass in spec.smokedGlassPoints {
                let appKitPt = NSPoint(x: glass.x, y: CGFloat(spec.expectedHeight) - glass.y)
                XCTAssertNotNil(shapedRoot.hitTest(appKitPt), "\(spec.name) smoked glass \(glass) must stay clickable")
            }
            for solid in spec.solidHullPoints {
                let appKitPt = NSPoint(x: solid.x, y: CGFloat(spec.expectedHeight) - solid.y)
                XCTAssertNotNil(shapedRoot.hitTest(appKitPt), "\(spec.name) solid hull \(solid) must remain hit-testable")
            }

            let layout = try XCTUnwrap(controller.activeSkinLayoutForTesting)
            let islands = try XCTUnwrap(layout.islands)
            let interiorRect = try XCTUnwrap(controller.currentChromeInteriorView?.interiorRect)

            let channelsIsland = try XCTUnwrap(controller.channelsIslandViewForTesting, "\(spec.name) channels island missing")
            let screenIsland = try XCTUnwrap(controller.screenIslandViewForTesting, "\(spec.name) screen island missing")
            XCTAssertEqual(channelsIsland.frame, FreeformIslandView.frameInInterior(islandRect: islands.channels.rect, interiorRect: interiorRect))
            XCTAssertEqual(screenIsland.frame, FreeformIslandView.frameInInterior(islandRect: islands.screen.rect, interiorRect: interiorRect))
            if let composerDescriptor = islands.composer {
                let composerIsland = try XCTUnwrap(controller.composerIslandViewForTesting, "\(spec.name) composer island missing")
                XCTAssertEqual(composerIsland.frame, FreeformIslandView.frameInInterior(islandRect: composerDescriptor.rect, interiorRect: interiorRect))
            }

            XCTAssertTrue(controller.splitViewForTesting.isHidden)
            XCTAssertNil(controller.channelVesselViewForTesting.superview)
            XCTAssertNil(controller.vesselSeamViewForTesting.superview)

            XCTAssertNotNil(controller.chromeWindowControlButton(.closeButton))
            XCTAssertNotNil(controller.chromeWindowControlButton(.miniaturizeButton))
            XCTAssertNotNil(controller.chromeWindowControlButton(.zoomButton))
            XCTAssertEqual(controller.chromeDragOverlaysForTesting.count, spec.expectedDragCount)

            let host = try XCTUnwrap(controller.currentChromeHostView)
            XCTAssertEqual(Set(host.renderers.map(\.id)), spec.expectedAnimationIDs)

            let particleRenderers = host.renderers.compactMap { $0 as? ParticleLayerRenderer }
            XCTAssertEqual(particleRenderers.count, spec.expectedParticleCount)
            for particle in particleRenderers {
                let cellContents = (particle.layer as? CAEmitterLayer)?.emitterCells?.first?.contents
                let sprite = try XCTUnwrap(cellContents.map { $0 as! CGImage }, "\(spec.name) particle \(particle.id) missing sprite")
                XCTAssertEqual(sprite.width, 48)
                XCTAssertEqual(sprite.height, 48)
            }
            if let expectedPhysics = spec.expectedParticlePhysics {
                let targetParticle = try XCTUnwrap(particleRenderers.first { $0.id == expectedPhysics.id })
                let cell = try XCTUnwrap((targetParticle.layer as? CAEmitterLayer)?.emitterCells?.first)
                XCTAssertEqual(cell.yAcceleration, expectedPhysics.yAcceleration, accuracy: 0.001)
                XCTAssertEqual(Double(cell.scaleSpeed), Double(expectedPhysics.scaleSpeed), accuracy: 0.001)
            }

            for expectedLed in spec.expectedLeds {
                let ledRenderer = try XCTUnwrap(host.renderers.first { $0.id == expectedLed.id } as? LEDArrayLayerRenderer)
                XCTAssertEqual(ledRenderer._testCellCount, expectedLed.count, "\(spec.name) LED \(expectedLed.id) cell count")
            }

            let spriteRenderer = try XCTUnwrap(host.renderers.compactMap { $0 as? SpriteAnimLayerRenderer }.first)
            XCTAssertNotNil(spriteRenderer.layer.contents)

            let glowRenderer = try XCTUnwrap(host.renderers.first { $0.id == spec.expectedGlowID } as? ShaderPresetLayerRenderer)
            let glowBitmap = try XCTUnwrap(glowRenderer.layer.contents.map { $0 as! CGImage })
            XCTAssertEqual(pixelAlpha(in: glowBitmap, x: 0, y: 0), 0)
            XCTAssertGreaterThan(pixelAlpha(in: glowBitmap, x: glowBitmap.width / 2, y: glowBitmap.height / 2), 0)
        }
    }

    private func makeController(skinName: String) throws -> MainWindowController {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("holoscape-futuristic-skins-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        let configService = ConfigService(configDir: tempRoot)
        var config = configService.load()
        config.appearance.skinName = skinName
        configService.save(config)
        let channelManager = ChannelManager(configService: configService)
        return MainWindowController(channelManager: channelManager, configService: configService)
    }

    private func cgRect(_ r: SkinRect) -> CGRect {
        CGRect(x: r.x, y: r.y, width: r.width, height: r.height)
    }

    private func pixelAlpha(in image: CGImage, x: Int, y: Int) -> UInt8 {
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return 0 }
        ctx.draw(
            image,
            in: CGRect(
                x: -CGFloat(x),
                y: -CGFloat(image.height - 1 - y),
                width: CGFloat(image.width),
                height: CGFloat(image.height)
            )
        )
        return pixel[3]
    }
}
