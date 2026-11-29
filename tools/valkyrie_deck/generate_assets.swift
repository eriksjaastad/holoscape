#!/usr/bin/env swift
// Asset generator for the ValkyrieDeck bundled v4 futuristic chrome skin.
// Round 7 Swept-Wing Fighter HUD Visor silhouette:
//   - 1120×640 logical (2240×1280 @2x) wide forward-swept stealth visor with
//     dramatic open lower-flank sky voids (`alpha == 0`) on both sides.
//   - Trapezoidal central HUD visor `screen` island (`x: 146..736, y: 66..474`).
//   - Angled swept RIGHT wing containing the `channels` island via polygon path
//     (`x: 730..1086, y: 88..474`) across an open wing-root intake gap.
//   - Disconnected narrow HUD `composer` bar (`x: 204..796, y: 514..634`, 120pt tall)
//     floating below a 26pt pure open air gap (`y: 484..510`, `alpha == 0`).
//   - Retargeted top reticule horns, dual opposing LED chevron scanners, pitch
//     ladder sprite sheet, and custom delta spark additive particles.
//
// Usage:
//   env CLANG_MODULE_CACHE_PATH=/tmp/holoscape-clang-cache swift tools/valkyrie_deck/generate_assets.swift

import AppKit
import CoreGraphics
import Foundation

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
let repoRoot = scriptURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let assetsDir = repoRoot.appendingPathComponent("Sources/Holoscape/Resources/Skins/ValkyrieDeck/assets", isDirectory: true)

try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)

let logicalWidth: CGFloat = 1120
let logicalHeight: CGFloat = 640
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
        throw NSError(domain: "ValkyrieDeck", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
    }
    bitmap.size = NSSize(width: CGFloat(pixelWidth) / scaleFactor, height: CGFloat(pixelHeight) / scaleFactor)
    guard let graphicsContext = NSGraphicsContext(bitmapImageRep: bitmap) else {
        throw NSError(domain: "ValkyrieDeck", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create graphics context"])
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphicsContext
    let ctx = graphicsContext.cgContext
    ctx.translateBy(x: 0, y: CGFloat(pixelHeight) / scaleFactor)
    ctx.scaleBy(x: 1, y: -1)
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    return (bitmap, ctx)
}

func writePNG(_ bitmap: NSBitmapImageRep, to url: URL) throws {
    guard let data = bitmap.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "ValkyrieDeck", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    try data.write(to: url)
    print("wrote \(url.path) (\(bitmap.pixelsWide)x\(bitmap.pixelsHigh))")
}

func polygonPath(_ points: [CGPoint]) -> CGPath {
    let path = CGMutablePath()
    guard let first = points.first else { return path }
    path.move(to: first)
    for pt in points.dropFirst() {
        path.addLine(to: pt)
    }
    path.closeSubpath()
    return path
}

func chamferedRectPath(_ rect: CGRect, tl: CGFloat = 8, tr: CGFloat = 8, br: CGFloat = 8, bl: CGFloat = 8) -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: rect.minX + tl, y: rect.minY))
    path.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY))
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + tr))
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br))
    path.addLine(to: CGPoint(x: rect.maxX - br, y: rect.maxY))
    path.addLine(to: CGPoint(x: rect.minX + bl, y: rect.maxY))
    path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - bl))
    path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tl))
    path.closeSubpath()
    return path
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

func clearPolygon(_ ctx: CGContext, _ points: [CGPoint]) {
    ctx.saveGState()
    ctx.setBlendMode(.clear)
    ctx.addPath(polygonPath(points))
    ctx.fillPath()
    ctx.restoreGState()
}

func drawAvionicsGlowStroke(_ ctx: CGContext, _ cgPath: CGPath, glowHex: String, coreHex: String, width: CGFloat = 1.15) {
    ctx.saveGState()
    ctx.addPath(cgPath)
    ctx.setStrokeColor(color(glowHex, alpha: 0.22))
    ctx.setLineWidth(width * 2.8)
    ctx.strokePath()

    ctx.addPath(cgPath)
    ctx.setStrokeColor(color(coreHex, alpha: 0.90))
    ctx.setLineWidth(width)
    ctx.strokePath()
    ctx.restoreGState()
}

func drawVisorReticles(_ ctx: CGContext, clipPath: CGPath, tickColor: CGColor) {
    ctx.saveGState()
    ctx.addPath(clipPath)
    ctx.clip()
    // Subtle angled cockpit HUD pitch ticks along both sloped trapezoid edges
    for row in 0..<7 {
        let y = CGFloat(110 + row * 52)
        strokeLine(ctx, from: CGPoint(x: 158, y: y), to: CGPoint(x: 186, y: y), color: tickColor, width: 1.0)
        strokeLine(ctx, from: CGPoint(x: 706, y: y), to: CGPoint(x: 730, y: y), color: tickColor, width: 1.0)
    }
    ctx.restoreGState()
}

func renderChrome(opaque: Bool) throws -> NSBitmapImageRep {
    let pixelWidth = Int(logicalWidth * scale)
    let pixelHeight = Int(logicalHeight * scale)
    let (bitmap, ctx) = try makeBitmapContext(pixelWidth: pixelWidth, pixelHeight: pixelHeight, scaleFactor: scale)
    defer { NSGraphicsContext.restoreGraphicsState() }

    let armorAlpha: CGFloat = opaque ? 1.0 : 0.94
    let canopyGlassAlpha: CGFloat = opaque ? 1.0 : 0.72
    let visorStripAlpha: CGFloat = opaque ? 1.0 : 0.62

    // MARK: - 1. Forward-Swept Left Fighter Winglet (x: 12..154, y: 104..376)
    // Lower-left flank (x: 0..210, y: 396..640) remains pure alpha == 0 desktop sky.
    let leftWingArmor = polygonPath([
        CGPoint(x: 14, y: 170),
        CGPoint(x: 136, y: 104),
        CGPoint(x: 154, y: 104),
        CGPoint(x: 180, y: 368),
        CGPoint(x: 148, y: 374),
        CGPoint(x: 20, y: 276),
    ])
    fillGradientPath(
        ctx,
        leftWingArmor,
        start: CGPoint(x: 14, y: 104),
        end: CGPoint(x: 188, y: 400),
        colors: [
            color("#212936", alpha: armorAlpha),
            color("#0f141c", alpha: armorAlpha),
            color("#18212d", alpha: armorAlpha),
        ],
        locations: [0, 0.5, 1]
    )
    drawAvionicsGlowStroke(ctx, leftWingArmor, glowHex: "#36e2ff", coreHex: "#ff9e2c", width: 1.15)

    // Punch a clean open swept intake aperture through the left delta winglet (alpha == 0)
    let leftIntakeCutout = [
        CGPoint(x: 42, y: 218),
        CGPoint(x: 120, y: 194),
        CGPoint(x: 144, y: 320),
        CGPoint(x: 52, y: 274),
    ]
    clearPolygon(ctx, leftIntakeCutout)
    drawAvionicsGlowStroke(ctx, polygonPath(leftIntakeCutout), glowHex: "#ff9e2c", coreHex: "#36e2ff", width: 0.95)

    // Left LED scanner housing bay (x: 28..142, y: 156..186)
    let leftLedBay = chamferedRectPath(CGRect(x: 28, y: 156, width: 114, height: 28), tl: 5, tr: 5, br: 5, bl: 5)
    fillPath(ctx, leftLedBay, fill: color("#0a1017", alpha: armorAlpha), stroke: color("#36e2ff", alpha: 0.72), lineWidth: 1.0)

    // MARK: - 2. Top Canopy Horns & Central Heads-Up Visor Bridge (x: 156..748, y: 8..68)
    // Open twin sky V-notches carve into top edge above y: 20 at x: 310..326 and x: 632..648.
    let canopyBrow = polygonPath([
        CGPoint(x: 174, y: 44),
        CGPoint(x: 194, y: 10),   // left reticule horn peak
        CGPoint(x: 300, y: 10),
        CGPoint(x: 310, y: 20),   // left sky V-notch
        CGPoint(x: 326, y: 20),
        CGPoint(x: 336, y: 10),
        CGPoint(x: 622, y: 10),
        CGPoint(x: 632, y: 20),   // right sky V-notch
        CGPoint(x: 648, y: 20),
        CGPoint(x: 658, y: 8),    // right reticule horn peak
        CGPoint(x: 734, y: 8),
        CGPoint(x: 748, y: 40),
        CGPoint(x: 726, y: 66),
        CGPoint(x: 156, y: 66),
    ])
    fillGradientPath(
        ctx,
        canopyBrow,
        start: CGPoint(x: 156, y: 8),
        end: CGPoint(x: 760, y: 68),
        colors: [color("#222b38", alpha: armorAlpha), color("#0f141c", alpha: armorAlpha)]
    )
    drawAvionicsGlowStroke(ctx, canopyBrow, glowHex: "#36e2ff", coreHex: "#36e2ff", width: 1.15)

    // Traffic light armored horn pod (x: 208..298, y: 20..48)
    let dockPod = chamferedRectPath(CGRect(x: 208, y: 20, width: 90, height: 28), tl: 7, tr: 6, br: 6, bl: 7)
    fillPath(ctx, dockPod, fill: color("#0e151f", alpha: armorAlpha), stroke: color("#ff9e2c", alpha: 0.78), lineWidth: 1.0)

    // Beveled Translucent Amber/Cyan Heads-Up Visor Strip (x: 334..622, y: 14..58)
    let hudVisor = chamferedRectPath(CGRect(x: 334, y: 14, width: 288, height: 44), tl: 8, tr: 8, br: 6, bl: 6)
    fillGradientPath(
        ctx,
        hudVisor,
        start: CGPoint(x: 334, y: 14),
        end: CGPoint(x: 622, y: 58),
        colors: [color("#15252f", alpha: visorStripAlpha), color("#281d10", alpha: visorStripAlpha)]
    )
    fillPath(ctx, hudVisor, fill: color("#000000", alpha: 0), stroke: color("#36e2ff", alpha: 0.80), lineWidth: 1.0)

    // Right shoulder intake spark aperture (x: 662..748, y: 14..56)
    let shoulderPod = chamferedRectPath(CGRect(x: 662, y: 14, width: 86, height: 42), tl: 6, tr: 10, br: 6, bl: 6)
    fillPath(ctx, shoulderPod, fill: color("#0b131c", alpha: visorStripAlpha), stroke: color("#ff9e2c", alpha: 0.76), lineWidth: 1.0)

    // MARK: - 3. Wide Trapezoidal Cockpit `screen` Visor (x: 146..736, y: 66..474)
    let screenPoints = [
        CGPoint(x: 156, y: 66),
        CGPoint(x: 726, y: 66),
        CGPoint(x: 736, y: 88),
        CGPoint(x: 694, y: 474),
        CGPoint(x: 192, y: 474),
        CGPoint(x: 146, y: 88),
    ]
    let screenTrapezoid = polygonPath(screenPoints)
    fillGradientPath(
        ctx,
        screenTrapezoid,
        start: CGPoint(x: 146, y: 66),
        end: CGPoint(x: 736, y: 474),
        colors: [
            color("#0a121c", alpha: canopyGlassAlpha + (opaque ? 0 : 0.04)),
            color("#070b12", alpha: canopyGlassAlpha),
            color("#0b131e", alpha: canopyGlassAlpha + (opaque ? 0 : 0.04)),
        ],
        locations: [0, 0.5, 1]
    )
    drawVisorReticles(ctx, clipPath: screenTrapezoid, tickColor: color("#36e2ff", alpha: 0.16))
    drawAvionicsGlowStroke(ctx, screenTrapezoid, glowHex: "#36e2ff", coreHex: "#36e2ff", width: 1.45)

    // Heavy beveled lower cockpit chin bezel framing the upper side of the open sky gap
    let chinRim = polygonPath([
        CGPoint(x: 192, y: 474),
        CGPoint(x: 694, y: 474),
        CGPoint(x: 684, y: 484),
        CGPoint(x: 202, y: 484),
    ])
    fillPath(ctx, chinRim, fill: color("#161d28", alpha: armorAlpha), stroke: color("#ff9e2c", alpha: 0.72), lineWidth: 0.9)

    // MARK: - 4. Open Diagonal Wing-Root Intake Void & Twin Titanium Intake Spars
    // Spans diagonally between screen edge (736,88)->(694,474) and right wing inner edge (772,88)->(730,474).
    for sparY in [CGFloat(200), CGFloat(358)] {
        let t = (sparY - 88.0) / 386.0
        let leftX = 736.0 - 42.0 * t - 4.0
        let rightX = 772.0 - 42.0 * t + 4.0
        let spar = polygonPath([
            CGPoint(x: leftX, y: sparY),
            CGPoint(x: rightX, y: sparY + 6),
            CGPoint(x: rightX - 1.5, y: sparY + 15),
            CGPoint(x: leftX - 1.5, y: sparY + 9),
        ])
        fillPath(ctx, spar, fill: color("#18212c", alpha: armorAlpha), stroke: color("#36e2ff", alpha: 0.85), lineWidth: 0.9)
        strokeLine(ctx, from: CGPoint(x: leftX + 2, y: sparY + 4.5), to: CGPoint(x: rightX - 3, y: sparY + 10.5), color: color("#ff9e2c", alpha: 0.90), width: 1.6)
    }

    // MARK: - 5. Swept-Back RIGHT Wing Housing `channels` Island via Angled Path
    // Elevated upper leading-edge fairing cleanly holds right-wing chevron LEDs above the angled glass edge;
    // bottom trailing edge sweeps upward-outward so every edge of the wing has stealth angle.
    let rightWingOuterArmor = polygonPath([
        CGPoint(x: 766, y: 46),    // right wing shoulder fairing housing wingtip-chevron-leds-right
        CGPoint(x: 1108, y: 132),  // outer swept wingtip apex
        CGPoint(x: 1094, y: 178),
        CGPoint(x: 1068, y: 334),
        CGPoint(x: 1010, y: 454),
        CGPoint(x: 724, y: 482),
        CGPoint(x: 766, y: 84),
    ])
    fillGradientPath(
        ctx,
        rightWingOuterArmor,
        start: CGPoint(x: 766, y: 46),
        end: CGPoint(x: 1108, y: 482),
        colors: [
            color("#212b38", alpha: armorAlpha),
            color("#101620", alpha: armorAlpha),
            color("#19222e", alpha: armorAlpha),
        ],
        locations: [0, 0.5, 1]
    )
    drawAvionicsGlowStroke(ctx, rightWingOuterArmor, glowHex: "#ff9e2c", coreHex: "#36e2ff", width: 1.2)

    // Right wing upper leading-edge bezel bay holding `wingtip-chevron-leds-right` (cleanly above y=88..148 bevel)
    let rightLedPod = polygonPath([
        CGPoint(x: 846, y: 70),
        CGPoint(x: 984, y: 98),
        CGPoint(x: 980, y: 118),
        CGPoint(x: 842, y: 90),
    ])
    fillPath(ctx, rightLedPod, fill: color("#0a1017", alpha: armorAlpha), stroke: color("#ff9e2c", alpha: 0.78), lineWidth: 1.0)

    // Punch clean fully-angled `channels` smoked-glass bay matching `layout.islands.channels.path`
    let channelsPolyPoints = [
        CGPoint(x: 772, y: 88),
        CGPoint(x: 1086, y: 148),
        CGPoint(x: 1058, y: 326),
        CGPoint(x: 1004, y: 448),
        CGPoint(x: 730, y: 474),
    ]
    clearPolygon(ctx, channelsPolyPoints)
    let channelsPoly = polygonPath(channelsPolyPoints)
    fillGradientPath(
        ctx,
        channelsPoly,
        start: CGPoint(x: 730, y: 88),
        end: CGPoint(x: 1086, y: 474),
        colors: [
            color("#0b141f", alpha: canopyGlassAlpha + (opaque ? 0 : 0.04)),
            color("#080d14", alpha: canopyGlassAlpha),
        ]
    )
    drawAvionicsGlowStroke(ctx, channelsPoly, glowHex: "#36e2ff", coreHex: "#ff9e2c", width: 1.3)

    // MARK: - 6. Pure Open Sky Air Gap (y: 484..510, alpha == 0) + Floating Narrow HUD `composer` Bar
    // Hovering completely free below the cockpit canopy over open wallpaper!
    let composerFramePoints = [
        CGPoint(x: 200, y: 536),
        CGPoint(x: 222, y: 510),
        CGPoint(x: 778, y: 510),
        CGPoint(x: 800, y: 536),
        CGPoint(x: 766, y: 638),
        CGPoint(x: 234, y: 638),
    ]
    let composerArmor = polygonPath(composerFramePoints)
    fillGradientPath(
        ctx,
        composerArmor,
        start: CGPoint(x: 200, y: 510),
        end: CGPoint(x: 800, y: 638),
        colors: [color("#1f2733", alpha: armorAlpha), color("#0d121a", alpha: armorAlpha)]
    )
    drawAvionicsGlowStroke(ctx, composerArmor, glowHex: "#ff9e2c", coreHex: "#36e2ff", width: 1.25)

    // Composer smoked glass bay (`rect: { x: 204, y: 514, width: 592, height: 120 }`)
    let composerBayPoints = [
        CGPoint(x: 224, y: 514),
        CGPoint(x: 776, y: 514),
        CGPoint(x: 796, y: 538),
        CGPoint(x: 762, y: 634),
        CGPoint(x: 238, y: 634),
        CGPoint(x: 204, y: 538),
    ]
    clearPolygon(ctx, composerBayPoints)
    let composerBay = polygonPath(composerBayPoints)
    fillPath(
        ctx,
        composerBay,
        fill: color("#090f18", alpha: canopyGlassAlpha + (opaque ? 0 : 0.04)),
        stroke: color("#ff9e2c", alpha: 0.78),
        lineWidth: 1.2
    )

    // Twin swept stealth thruster winglets hugging composer left & right flanks (translucent outer shroud + bright edge)
    let sideWinglets: [([CGPoint], CGPoint, CGPoint)] = [
        (
            [CGPoint(x: 174, y: 544), CGPoint(x: 204, y: 536), CGPoint(x: 218, y: 588), CGPoint(x: 190, y: 596)],
            CGPoint(x: 184, y: 562),
            CGPoint(x: 202, y: 562)
        ),
        (
            [CGPoint(x: 796, y: 536), CGPoint(x: 826, y: 544), CGPoint(x: 810, y: 596), CGPoint(x: 782, y: 588)],
            CGPoint(x: 798, y: 562),
            CGPoint(x: 816, y: 562)
        ),
    ]
    for (pts, lineStart, lineEnd) in sideWinglets {
        fillPath(ctx, polygonPath(pts), fill: color("#121822", alpha: opaque ? 1.0 : 0.60), stroke: color("#ff9e2c", alpha: 0.85), lineWidth: 1.0)
        strokeLine(ctx, from: lineStart, to: lineEnd, color: color("#36e2ff", alpha: 0.95), width: 2.0)
    }

    return bitmap
}

func renderHorizonPitchLadderSheet() throws -> NSBitmapImageRep {
    let cols = 8
    let rows = 4
    let frameLogicalW: CGFloat = 128
    let frameLogicalH: CGFloat = 44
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
        let center = CGPoint(x: origin.x + frameLogicalW / 2, y: origin.y + frameLogicalH / 2)

        let bank = sin(phase) * 0.28
        let pitchShift = cos(phase * 2) * 4.0

        ctx.saveGState()
        ctx.clip(to: CGRect(x: origin.x + 6, y: origin.y + 4, width: frameLogicalW - 12, height: frameLogicalH - 8))
        ctx.translateBy(x: center.x, y: center.y + pitchShift)
        ctx.rotate(by: bank)

        strokeLine(ctx, from: CGPoint(x: -44, y: 0), to: CGPoint(x: -10, y: 0), color: color("#36e2ff", alpha: 0.92), width: 1.6)
        strokeLine(ctx, from: CGPoint(x: 10, y: 0), to: CGPoint(x: 44, y: 0), color: color("#36e2ff", alpha: 0.92), width: 1.6)

        for sign in [CGFloat(-1), CGFloat(1)] {
            let y = sign * 9.5
            let rungColor = color(sign < 0 ? "#36e2ff" : "#ff9e2c", alpha: 0.78)
            strokeLine(ctx, from: CGPoint(x: -26, y: y), to: CGPoint(x: -10, y: y), color: rungColor, width: 1.2)
            strokeLine(ctx, from: CGPoint(x: 10, y: y), to: CGPoint(x: 26, y: y), color: rungColor, width: 1.2)
            strokeLine(ctx, from: CGPoint(x: -26, y: y), to: CGPoint(x: -26, y: y - sign * 3.5), color: rungColor, width: 1.2)
            strokeLine(ctx, from: CGPoint(x: 26, y: y), to: CGPoint(x: 26, y: y - sign * 3.5), color: rungColor, width: 1.2)
        }
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(color("#ff9e2c", alpha: 0.95))
        ctx.setLineWidth(1.8)
        ctx.move(to: CGPoint(x: center.x - 8, y: center.y - 2))
        ctx.addLine(to: CGPoint(x: center.x - 3, y: center.y - 2))
        ctx.addLine(to: CGPoint(x: center.x, y: center.y + 3))
        ctx.addLine(to: CGPoint(x: center.x + 3, y: center.y - 2))
        ctx.addLine(to: CGPoint(x: center.x + 8, y: center.y - 2))
        ctx.strokePath()
        ctx.restoreGState()
    }
    return bitmap
}

func renderDeltaSparkSprite() throws -> NSBitmapImageRep {
    let size = 48
    let (bitmap, ctx) = try makeBitmapContext(pixelWidth: size, pixelHeight: size, scaleFactor: 1)
    defer { NSGraphicsContext.restoreGraphicsState() }

    let center = CGPoint(x: CGFloat(size) / 2, y: CGFloat(size) / 2)
    guard let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.96),
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.32),
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
        ] as CFArray,
        locations: [0, 0.48, 1]
    ) else {
        throw NSError(domain: "ValkyrieDeck", code: 4)
    }
    ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: 22, options: [])

    let chevron = polygonPath([
        CGPoint(x: 24, y: 7),
        CGPoint(x: 38, y: 36),
        CGPoint(x: 24, y: 27),
        CGPoint(x: 10, y: 36),
    ])
    ctx.addPath(chevron)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.96))
    ctx.fillPath()
    return bitmap
}

try writePNG(try renderChrome(opaque: false), to: assetsDir.appendingPathComponent("chrome@2x.png"))
try writePNG(try renderChrome(opaque: true), to: assetsDir.appendingPathComponent("chrome-opaque@2x.png"))
try writePNG(try renderHorizonPitchLadderSheet(), to: assetsDir.appendingPathComponent("horizon-pitch-ladder.png"))
try writePNG(try renderDeltaSparkSprite(), to: assetsDir.appendingPathComponent("delta-spark.png"))
