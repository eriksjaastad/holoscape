#!/usr/bin/env swift
// Asset generator for the SynapseWeb bundled v4 futuristic chrome skin (Round 7).
// Exploded Neural Constellation (1080x760 logical / 2160x1520 @2x):
//   - Physically separated organic pods (upper-left channels, upper-right screen,
//     detached lower composer across an open desktop chasm) + 6 floating ganglion orbs.
//   - Joined strictly by sinuous dual-tone neural axons over >= 35% alpha==0 desktop void.
//   - Smoked indigo glass (0.36 alpha) so bright wallpaper glows beneath crisp opaque text.
// Plus: 32-frame 4x8 action-potential waveform sprite sheet + 48x48 additive spore sprite.

import AppKit
import CoreGraphics
import Foundation

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
let repoRoot = scriptURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let assetsDir = repoRoot.appendingPathComponent("Sources/Holoscape/Resources/Skins/SynapseWeb/assets", isDirectory: true)

try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)

let logicalWidth: CGFloat = 1080
let logicalHeight: CGFloat = 760
let scale: CGFloat = 2

func color(_ hex: String, alpha: CGFloat = 1.0) -> CGColor {
    let clean = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    let value = UInt64(clean, radix: 16) ?? 0
    let r = CGFloat((value >> 16) & 0xff) / 255.0
    let g = CGFloat((value >> 8) & 0xff) / 255.0
    let b = CGFloat(value & 0xff) / 255.0
    return CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [r, g, b, alpha])!
}

func makeBitmapContext(pixelWidth: Int, pixelHeight: Int, scaleFactor: CGFloat) throws -> (NSBitmapImageRep, CGContext) {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelWidth,
        pixelsHigh: pixelHeight,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw NSError(domain: "SynapseWeb", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
    }
    bitmap.size = NSSize(width: CGFloat(pixelWidth) / scaleFactor, height: CGFloat(pixelHeight) / scaleFactor)
    guard let graphicsContext = NSGraphicsContext(bitmapImageRep: bitmap) else {
        throw NSError(domain: "SynapseWeb", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create graphics context"])
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphicsContext
    let ctx = graphicsContext.cgContext
    ctx.clear(CGRect(x: 0, y: 0, width: CGFloat(pixelWidth) / scaleFactor, height: CGFloat(pixelHeight) / scaleFactor))
    if scaleFactor != 1 {
        ctx.translateBy(x: 0, y: CGFloat(pixelHeight) / scaleFactor)
        ctx.scaleBy(x: 1, y: -1)
    } else {
        ctx.translateBy(x: 0, y: CGFloat(pixelHeight))
        ctx.scaleBy(x: 1, y: -1)
    }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    return (bitmap, ctx)
}

func writePNG(_ bitmap: NSBitmapImageRep, to url: URL) throws {
    guard let data = bitmap.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "SynapseWeb", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try data.write(to: url)
    print("wrote \(url.path) (\(bitmap.pixelsWide)x\(bitmap.pixelsHigh))")
}

func roundedRectPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func fillPath(_ ctx: CGContext, _ cgPath: CGPath, fill: CGColor, stroke: CGColor? = nil, lineWidth: CGFloat = 1) {
    ctx.addPath(cgPath)
    ctx.setFillColor(fill)
    ctx.fillPath()
    if let stroke {
        ctx.addPath(cgPath)
        ctx.setStrokeColor(stroke)
        ctx.setLineWidth(lineWidth)
        ctx.strokePath()
    }
}

func fillGradientPath(_ ctx: CGContext, _ cgPath: CGPath, start: CGPoint, end: CGPoint, colors: [CGColor], locations: [CGFloat] = [0, 1]) {
    guard let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: colors as CFArray,
        locations: locations
    ) else { return }
    ctx.saveGState()
    ctx.addPath(cgPath)
    ctx.clip()
    ctx.drawLinearGradient(gradient, start: start, end: end, options: [])
    ctx.restoreGState()
}

func strokeLine(_ ctx: CGContext, from: CGPoint, to: CGPoint, color: CGColor, width: CGFloat = 1) {
    ctx.setStrokeColor(color)
    ctx.setLineWidth(width)
    ctx.move(to: from)
    ctx.addLine(to: to)
    ctx.strokePath()
}

func drawBioNeuralStroke(_ ctx: CGContext, _ cgPath: CGPath, glowHex: String, coreHex: String, width: CGFloat = 1.3) {
    ctx.saveGState()
    ctx.addPath(cgPath)
    ctx.setStrokeColor(color(glowHex, alpha: 0.28))
    ctx.setLineWidth(width * 2.4)
    ctx.strokePath()

    ctx.addPath(cgPath)
    ctx.setStrokeColor(color(coreHex, alpha: 0.92))
    ctx.setLineWidth(width)
    ctx.strokePath()
    ctx.restoreGState()
}

func drawAxonCurve(
    _ ctx: CGContext,
    from p0: CGPoint,
    to p1: CGPoint,
    c1: CGPoint,
    c2: CGPoint,
    coreHex: String,
    sheathAlpha: CGFloat
) {
    let curve = CGMutablePath()
    curve.move(to: p0)
    curve.addCurve(to: p1, control1: c1, control2: c2)

    ctx.saveGState()
    ctx.setLineCap(.round)
    // Solid bio-chitin outer conduit sheath (kept thin so >35% canvas stays open void)
    ctx.addPath(curve)
    ctx.setStrokeColor(color("#130e29", alpha: sheathAlpha))
    ctx.setLineWidth(7.5)
    ctx.strokePath()

    ctx.addPath(curve)
    ctx.setStrokeColor(color(coreHex, alpha: 0.42))
    ctx.setLineWidth(3.2)
    ctx.strokePath()

    ctx.addPath(curve)
    ctx.setStrokeColor(color(coreHex, alpha: 0.94))
    ctx.setLineWidth(1.3)
    ctx.strokePath()
    ctx.restoreGState()
}

func drawGanglionOrb(
    _ ctx: CGContext,
    center: CGPoint,
    radius: CGFloat,
    rimHex: String,
    coreHex: String,
    hullAlpha: CGFloat,
    glassAlpha: CGFloat
) {
    let outer = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    let innerR = radius * 0.52
    let inner = CGRect(x: center.x - innerR, y: center.y - innerR, width: innerR * 2, height: innerR * 2)

    let ring = CGPath(ellipseIn: outer, transform: nil)
    fillGradientPath(
        ctx,
        ring,
        start: CGPoint(x: outer.minX, y: outer.minY),
        end: CGPoint(x: outer.maxX, y: outer.maxY),
        colors: [color("#191336", alpha: hullAlpha), color("#0b0a1c", alpha: hullAlpha)]
    )
    ctx.setStrokeColor(color(rimHex, alpha: 0.9))
    ctx.setLineWidth(1.4)
    ctx.strokeEllipse(in: outer)

    // Smoked-glass nucleus inside each ganglion satellite
    ctx.saveGState()
    ctx.setBlendMode(.clear)
    ctx.fillEllipse(in: inner)
    ctx.restoreGState()

    ctx.setFillColor(color("#09091a", alpha: glassAlpha))
    ctx.fillEllipse(in: inner)
    if let rg = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [color(coreHex, alpha: 0.65), color(coreHex, alpha: 0.0)] as CFArray,
        locations: [0, 1]
    ) {
        ctx.drawRadialGradient(rg, startCenter: center, startRadius: 0, endCenter: center, endRadius: innerR, options: [])
    }
    ctx.setStrokeColor(color(coreHex, alpha: 0.85))
    ctx.setLineWidth(1.0)
    ctx.strokeEllipse(in: inner)
}

func renderChrome(opaque: Bool) throws -> NSBitmapImageRep {
    let (bitmap, ctx) = try makeBitmapContext(
        pixelWidth: Int(logicalWidth * scale),
        pixelHeight: Int(logicalHeight * scale),
        scaleFactor: scale
    )
    defer { NSGraphicsContext.restoreGraphicsState() }

    let hullAlpha: CGFloat = opaque ? 1.0 : 0.96
    let glassAlpha: CGFloat = opaque ? 0.98 : 0.74
    let composerGlassAlpha: CGFloat = opaque ? 0.98 : 0.76
    let orbGlassAlpha: CGFloat = opaque ? 0.96 : 0.52

    let channelsHullRect = CGRect(x: 24, y: 74, width: 254, height: 432)
    let channelsHull = roundedRectPath(channelsHullRect, radius: 44)
    let screenHullRect = CGRect(x: 394, y: 74, width: 624, height: 444)
    let screenHull = roundedRectPath(screenHullRect, radius: 42)
    let composerHullRect = CGRect(x: 414, y: 584, width: 560, height: 142)
    let composerHull = roundedRectPath(composerHullRect, radius: 44)

    // MARK: 1. Sinuous Neural Axons Crossing Open Desktop Chasms (underneath pods)
    let orbA = CGPoint(x: 338, y: 184)
    let orbB = CGPoint(x: 342, y: 412)
    let orbC = CGPoint(x: 108, y: 598)
    let orbD = CGPoint(x: 238, y: 668)
    let orbE = CGPoint(x: 1046, y: 294)
    let orbF = CGPoint(x: 1014, y: 656)

    // Channels ↔ OrbA ↔ Screen
    drawAxonCurve(ctx, from: CGPoint(x: 274, y: 156), to: orbA, c1: CGPoint(x: 304, y: 156), c2: CGPoint(x: 312, y: 184), coreHex: "#35f2ff", sheathAlpha: hullAlpha)
    drawAxonCurve(ctx, from: orbA, to: CGPoint(x: 398, y: 184), c1: CGPoint(x: 364, y: 184), c2: CGPoint(x: 374, y: 184), coreHex: "#ff4fd8", sheathAlpha: hullAlpha)
    // Cross-chasm secondary strand
    drawAxonCurve(ctx, from: CGPoint(x: 274, y: 264), to: CGPoint(x: 398, y: 298), c1: CGPoint(x: 328, y: 254), c2: CGPoint(x: 348, y: 312), coreHex: "#35f2ff", sheathAlpha: hullAlpha)

    // Channels ↔ OrbB ↔ Screen & Composer
    drawAxonCurve(ctx, from: CGPoint(x: 274, y: 400), to: orbB, c1: CGPoint(x: 306, y: 400), c2: CGPoint(x: 316, y: 412), coreHex: "#ff4fd8", sheathAlpha: hullAlpha)
    drawAxonCurve(ctx, from: orbB, to: CGPoint(x: 398, y: 410), c1: CGPoint(x: 366, y: 412), c2: CGPoint(x: 378, y: 410), coreHex: "#35f2ff", sheathAlpha: hullAlpha)
    drawAxonCurve(ctx, from: orbB, to: CGPoint(x: 422, y: 654), c1: CGPoint(x: 356, y: 530), c2: CGPoint(x: 372, y: 642), coreHex: "#ff4fd8", sheathAlpha: hullAlpha)

    // Twin short dorsal neural stalks bridging Screen top (y=76) up to floating Screen Brow (y=56)
    drawAxonCurve(ctx, from: CGPoint(x: 494, y: 52), to: CGPoint(x: 494, y: 78), c1: CGPoint(x: 488, y: 62), c2: CGPoint(x: 498, y: 68), coreHex: "#ff4fd8", sheathAlpha: hullAlpha)
    drawAxonCurve(ctx, from: CGPoint(x: 680, y: 52), to: CGPoint(x: 680, y: 78), c1: CGPoint(x: 674, y: 62), c2: CGPoint(x: 686, y: 68), coreHex: "#35f2ff", sheathAlpha: hullAlpha)
    drawAxonCurve(ctx, from: CGPoint(x: 874, y: 52), to: CGPoint(x: 874, y: 78), c1: CGPoint(x: 878, y: 62), c2: CGPoint(x: 870, y: 68), coreHex: "#35f2ff", sheathAlpha: hullAlpha)
    // Short stalk from Moon Apex Crest (y=48) down to Channels top (y=76)
    drawAxonCurve(ctx, from: CGPoint(x: 150, y: 46), to: CGPoint(x: 150, y: 78), c1: CGPoint(x: 146, y: 58), c2: CGPoint(x: 154, y: 66), coreHex: "#35f2ff", sheathAlpha: hullAlpha)

    // Horizontal chasm vertical-curved axons (Screen bottom y=514 → Composer top y=588)
    drawAxonCurve(ctx, from: CGPoint(x: 526, y: 514), to: CGPoint(x: 518, y: 588), c1: CGPoint(x: 512, y: 544), c2: CGPoint(x: 534, y: 558), coreHex: "#35f2ff", sheathAlpha: hullAlpha)
    drawAxonCurve(ctx, from: CGPoint(x: 694, y: 514), to: CGPoint(x: 694, y: 588), c1: CGPoint(x: 682, y: 546), c2: CGPoint(x: 706, y: 556), coreHex: "#ff4fd8", sheathAlpha: hullAlpha)
    drawAxonCurve(ctx, from: CGPoint(x: 862, y: 514), to: CGPoint(x: 870, y: 588), c1: CGPoint(x: 876, y: 544), c2: CGPoint(x: 854, y: 558), coreHex: "#35f2ff", sheathAlpha: hullAlpha)

    // Lower-left floating constellation (Channels → OrbC → OrbD → Composer)
    drawAxonCurve(ctx, from: CGPoint(x: 136, y: 502), to: orbC, c1: CGPoint(x: 130, y: 546), c2: CGPoint(x: 112, y: 564), coreHex: "#35f2ff", sheathAlpha: hullAlpha)
    drawAxonCurve(ctx, from: orbC, to: orbD, c1: CGPoint(x: 158, y: 626), c2: CGPoint(x: 188, y: 662), coreHex: "#ff4fd8", sheathAlpha: hullAlpha)
    drawAxonCurve(ctx, from: orbD, to: CGPoint(x: 418, y: 672), c1: CGPoint(x: 310, y: 676), c2: CGPoint(x: 364, y: 672), coreHex: "#35f2ff", sheathAlpha: hullAlpha)

    // Right peripheral receptor axons
    drawAxonCurve(ctx, from: CGPoint(x: 1014, y: 260), to: orbE, c1: CGPoint(x: 1034, y: 266), c2: CGPoint(x: 1044, y: 278), coreHex: "#ff4fd8", sheathAlpha: hullAlpha)
    drawAxonCurve(ctx, from: CGPoint(x: 970, y: 664), to: orbF, c1: CGPoint(x: 992, y: 664), c2: CGPoint(x: 1002, y: 658), coreHex: "#35f2ff", sheathAlpha: hullAlpha)

    // Asymmetrical outer chitinous bio-tendril loops hugging flanks (creating organic curved silhouettes + hollow voids!)
    // Left flank neural tendril ribcage outside `channels` (x = 8..28)
    drawAxonCurve(ctx, from: CGPoint(x: 34, y: 140), to: CGPoint(x: 26, y: 280), c1: CGPoint(x: 4, y: 170), c2: CGPoint(x: 4, y: 250), coreHex: "#35f2ff", sheathAlpha: hullAlpha)
    drawAxonCurve(ctx, from: CGPoint(x: 26, y: 310), to: CGPoint(x: 34, y: 446), c1: CGPoint(x: 6, y: 342), c2: CGPoint(x: 8, y: 420), coreHex: "#ff4fd8", sheathAlpha: hullAlpha)
    // Right flank exoskeleton mandible arcs outside `screen` (x = 1014..1064)
    drawAxonCurve(ctx, from: CGPoint(x: 1004, y: 112), to: CGPoint(x: 1018, y: 244), c1: CGPoint(x: 1054, y: 132), c2: CGPoint(x: 1060, y: 214), coreHex: "#ff4fd8", sheathAlpha: hullAlpha)
    drawAxonCurve(ctx, from: CGPoint(x: 1018, y: 342), to: CGPoint(x: 1004, y: 472), c1: CGPoint(x: 1058, y: 374), c2: CGPoint(x: 1052, y: 446), coreHex: "#35f2ff", sheathAlpha: hullAlpha)
    // Composer flanking ventral pincer tendrils
    drawAxonCurve(ctx, from: CGPoint(x: 428, y: 696), to: CGPoint(x: 368, y: 726), c1: CGPoint(x: 404, y: 718), c2: CGPoint(x: 384, y: 726), coreHex: "#35f2ff", sheathAlpha: hullAlpha)
    drawAxonCurve(ctx, from: CGPoint(x: 960, y: 696), to: CGPoint(x: 1020, y: 724), c1: CGPoint(x: 984, y: 716), c2: CGPoint(x: 1004, y: 724), coreHex: "#ff4fd8", sheathAlpha: hullAlpha)

    // MARK: 2. Clear interior footprints of main pods BEFORE filling smoked glass
    for bay in [channelsHull, screenHull, composerHull] {
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        ctx.addPath(bay)
        ctx.fillPath()
        ctx.restoreGState()
    }

    // MARK: 3. Top Dorsal Crests (Cleanly separated above Screen/Channels over short axon stalks!)
    let moonCrest = roundedRectPath(CGRect(x: 78, y: 24, width: 146, height: 28), radius: 13)
    fillGradientPath(ctx, moonCrest, start: CGPoint(x: 78, y: 24), end: CGPoint(x: 224, y: 52), colors: [color("#191336", alpha: hullAlpha), color("#0d0b22", alpha: hullAlpha)])
    drawBioNeuralStroke(ctx, moonCrest, glowHex: "#35f2ff", coreHex: "#35f2ff", width: 1.1)

    let screenBrow = roundedRectPath(CGRect(x: 432, y: 12, width: 544, height: 44), radius: 18)
    fillGradientPath(ctx, screenBrow, start: CGPoint(x: 432, y: 12), end: CGPoint(x: 976, y: 56), colors: [color("#181134", alpha: hullAlpha), color("#0d152a", alpha: hullAlpha)])
    drawBioNeuralStroke(ctx, screenBrow, glowHex: "#ff4fd8", coreHex: "#35f2ff", width: 1.2)

    let dockPad = roundedRectPath(CGRect(x: 448, y: 19, width: 88, height: 30), radius: 10)
    fillPath(ctx, dockPad, fill: color("#090918", alpha: 1.0), stroke: color("#ff4fd8", alpha: 0.85), lineWidth: 1.1)

    let ledBay = roundedRectPath(CGRect(x: 564, y: 22, width: 196, height: 22), radius: 8)
    fillPath(ctx, ledBay, fill: color("#080814", alpha: 0.95), stroke: color("#35f2ff", alpha: 0.68), lineWidth: 1.0)

    let pulseChamber = roundedRectPath(CGRect(x: 790, y: 15, width: 164, height: 38), radius: 12)
    fillPath(ctx, pulseChamber, fill: color("#090b1a", alpha: 0.94), stroke: color("#ff4fd8", alpha: 0.82), lineWidth: 1.1)

    // MARK: 4. Three Smoked-Glass Organic Pods (channels, screen, detached composer)
    fillPath(ctx, channelsHull, fill: color("#080818", alpha: glassAlpha))
    let channelsRim = roundedRectPath(CGRect(x: 26, y: 76, width: 250, height: 428), radius: 42)
    drawBioNeuralStroke(ctx, channelsRim, glowHex: "#35f2ff", coreHex: "#35f2ff", width: 1.5)
    ctx.addPath(roundedRectPath(CGRect(x: 31, y: 81, width: 240, height: 418), radius: 37))
    ctx.setStrokeColor(color("#ff4fd8", alpha: 0.55))
    ctx.setLineWidth(1.0)
    ctx.strokePath()

    fillPath(ctx, screenHull, fill: color("#070816", alpha: glassAlpha))
    let screenRim = roundedRectPath(CGRect(x: 396, y: 76, width: 620, height: 440), radius: 40)
    drawBioNeuralStroke(ctx, screenRim, glowHex: "#ff4fd8", coreHex: "#35f2ff", width: 1.6)
    ctx.addPath(roundedRectPath(CGRect(x: 401, y: 81, width: 610, height: 430), radius: 35))
    ctx.setStrokeColor(color("#ff4fd8", alpha: 0.50))
    ctx.setLineWidth(1.0)
    ctx.strokePath()

    fillPath(ctx, composerHull, fill: color("#09081a", alpha: composerGlassAlpha))
    let composerRim = roundedRectPath(CGRect(x: 416, y: 586, width: 556, height: 138), radius: 42)
    drawBioNeuralStroke(ctx, composerRim, glowHex: "#35f2ff", coreHex: "#ff4fd8", width: 1.5)

    // MARK: 5. Floating Decorative Ganglion Orbs (drawn cleanly over axon endpoints)
    drawGanglionOrb(ctx, center: orbA, radius: 22, rimHex: "#35f2ff", coreHex: "#ff4fd8", hullAlpha: hullAlpha, glassAlpha: orbGlassAlpha)
    drawGanglionOrb(ctx, center: orbB, radius: 19, rimHex: "#ff4fd8", coreHex: "#35f2ff", hullAlpha: hullAlpha, glassAlpha: orbGlassAlpha)
    drawGanglionOrb(ctx, center: orbC, radius: 26, rimHex: "#35f2ff", coreHex: "#35f2ff", hullAlpha: hullAlpha, glassAlpha: orbGlassAlpha)
    drawGanglionOrb(ctx, center: orbD, radius: 20, rimHex: "#ff4fd8", coreHex: "#ff4fd8", hullAlpha: hullAlpha, glassAlpha: orbGlassAlpha)
    drawGanglionOrb(ctx, center: orbE, radius: 15, rimHex: "#ff4fd8", coreHex: "#35f2ff", hullAlpha: hullAlpha, glassAlpha: orbGlassAlpha)
    drawGanglionOrb(ctx, center: orbF, radius: 17, rimHex: "#35f2ff", coreHex: "#ff4fd8", hullAlpha: hullAlpha, glassAlpha: orbGlassAlpha)

    return bitmap
}

func renderSynapsePulseSheet() throws -> NSBitmapImageRep {
    let cols = 8
    let rows = 4
    let frameLogicalW: CGFloat = 128
    let frameLogicalH: CGFloat = 48
    let totalLogicalW = frameLogicalW * CGFloat(cols)
    let totalLogicalH = frameLogicalH * CGFloat(rows)
    let (bitmap, ctx) = try makeBitmapContext(
        pixelWidth: Int(totalLogicalW * scale),
        pixelHeight: Int(totalLogicalH * scale),
        scaleFactor: scale
    )
    defer { NSGraphicsContext.restoreGraphicsState() }

    let totalFrames = cols * rows
    for index in 0..<totalFrames {
        let row = index / cols
        let col = index % cols
        let origin = CGPoint(x: CGFloat(col) * frameLogicalW, y: CGFloat(row) * frameLogicalH)
        let phase = CGFloat(index) / CGFloat(totalFrames) * (.pi * 2)
        let midY = origin.y + frameLogicalH / 2

        for channel in 0..<2 {
            let wave = CGMutablePath()
            let shift = phase + CGFloat(channel) * .pi
            let steps = 28
            for step in 0...steps {
                let t = CGFloat(step) / CGFloat(steps)
                let x = origin.x + 8 + t * (frameLogicalW - 16)
                let envelope = sin(t * .pi)
                let spike = sin(t * .pi * 4.0 - shift) * 14.0 * envelope
                let pt = CGPoint(x: x, y: midY + spike)
                if step == 0 {
                    wave.move(to: pt)
                } else {
                    wave.addLine(to: pt)
                }
            }
            ctx.addPath(wave)
            ctx.setStrokeColor(color(channel == 0 ? "#35f2ff" : "#ff4fd8", alpha: 0.88))
            ctx.setLineWidth(channel == 0 ? 1.8 : 1.5)
            ctx.strokePath()
        }

        let travelT = (CGFloat(index) / CGFloat(totalFrames))
        let nodeX = origin.x + 12 + travelT * (frameLogicalW - 24)
        let envelope = sin(travelT * .pi)
        let nodeY = midY + sin(travelT * .pi * 4.0 - phase) * 14.0 * envelope
        ctx.setFillColor(color("#ff4fd8", alpha: 0.35))
        ctx.fillEllipse(in: CGRect(x: nodeX - 6, y: nodeY - 6, width: 12, height: 12))
        ctx.setFillColor(color("#ffffff", alpha: 0.96))
        ctx.fillEllipse(in: CGRect(x: nodeX - 2.5, y: nodeY - 2.5, width: 5, height: 5))
    }
    return bitmap
}

func renderSynapseSporeSprite() throws -> NSBitmapImageRep {
    let size = 48
    let (bitmap, ctx) = try makeBitmapContext(pixelWidth: size, pixelHeight: size, scaleFactor: 1)
    defer { NSGraphicsContext.restoreGraphicsState() }

    let center = CGPoint(x: CGFloat(size) / 2, y: CGFloat(size) / 2)
    guard let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.96),
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.36),
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
        ] as CFArray,
        locations: [0, 0.48, 1]
    ) else {
        throw NSError(domain: "SynapseWeb", code: 4)
    }
    ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: 22, options: [])

    for branch in 0..<3 {
        let angle = CGFloat(branch) * (.pi * 2 / 3) - .pi / 2
        let tip = CGPoint(x: center.x + cos(angle) * 15, y: center.y + sin(angle) * 15)
        strokeLine(ctx, from: center, to: tip, color: CGColor(red: 1, green: 1, blue: 1, alpha: 0.92), width: 2.2)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.95))
        ctx.fillEllipse(in: CGRect(x: tip.x - 3, y: tip.y - 3, width: 6, height: 6))
    }
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10))
    return bitmap
}

try writePNG(try renderChrome(opaque: false), to: assetsDir.appendingPathComponent("chrome@2x.png"))
try writePNG(try renderChrome(opaque: true), to: assetsDir.appendingPathComponent("chrome-opaque@2x.png"))
try writePNG(try renderSynapsePulseSheet(), to: assetsDir.appendingPathComponent("synapse-pulse.png"))
try writePNG(try renderSynapseSporeSprite(), to: assetsDir.appendingPathComponent("synapse-spore.png"))
