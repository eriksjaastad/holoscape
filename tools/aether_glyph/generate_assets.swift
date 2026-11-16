#!/usr/bin/env swift
// Asset generator for the AetherGlyph bundled v4 futuristic chrome skin.
// Round 7 Hex Astrolabe silhouette:
//   - 1080×760 logical (2160×1520 @2x) elongated hex-diamond astrolabe chassis
//     with all four corners completely cut away (`alpha == 0`).
//   - Polygon-clipped hexagonal `screen` smoked-glass prism (`x: 80..736, y: 88..572`).
//   - Right-docked faceted `channels` crystal blade (`x: 772..1052, y: 112..648`)
//     separated by a wide open desktop portal bridged by razor rune filaments.
//   - Detached lower hexagonal `composer` crystal pod (`x: 146..722, y: 596..718`, 122pt tall).
//   - Top crown rotating astrolabe medallion, harmonic telemetry LEDs, and
//     custom diamond-rune additive particle sprites.
//
// Usage:
//   env CLANG_MODULE_CACHE_PATH=/tmp/holoscape-clang-cache swift tools/aether_glyph/generate_assets.swift

import AppKit
import CoreGraphics
import Foundation

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
let repoRoot = scriptURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let assetsDir = repoRoot.appendingPathComponent("Sources/Holoscape/Resources/Skins/AetherGlyph/assets", isDirectory: true)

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
        throw NSError(domain: "AetherGlyph", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
    }
    bitmap.size = NSSize(width: CGFloat(pixelWidth) / scaleFactor, height: CGFloat(pixelHeight) / scaleFactor)
    guard let graphicsContext = NSGraphicsContext(bitmapImageRep: bitmap) else {
        throw NSError(domain: "AetherGlyph", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create graphics context"])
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
        throw NSError(domain: "AetherGlyph", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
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

func chamferedRectPath(_ rect: CGRect, tl: CGFloat = 10, tr: CGFloat = 10, br: CGFloat = 10, bl: CGFloat = 10) -> CGPath {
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

func drawHaloStroke(_ ctx: CGContext, _ cgPath: CGPath, glowHex: String, coreHex: String, width: CGFloat = 1.15) {
    ctx.saveGState()
    ctx.addPath(cgPath)
    ctx.setStrokeColor(color(glowHex, alpha: 0.20))
    ctx.setLineWidth(width * 2.8)
    ctx.strokePath()

    ctx.addPath(cgPath)
    ctx.setStrokeColor(color(coreHex, alpha: 0.90))
    ctx.setLineWidth(width)
    ctx.strokePath()
    ctx.restoreGState()
}

func drawHaloRingArc(_ ctx: CGContext, center: CGPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat, glowHex: String, coreHex: String, alpha: CGFloat, lineWidth: CGFloat = 1.4) {
    ctx.saveGState()
    ctx.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
    ctx.setStrokeColor(color(glowHex, alpha: alpha * 0.42))
    ctx.setLineWidth(lineWidth * 3.2)
    ctx.strokePath()

    ctx.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
    ctx.setStrokeColor(color(coreHex, alpha: alpha))
    ctx.setLineWidth(lineWidth)
    ctx.strokePath()
    ctx.restoreGState()
}

func drawAstrolabeEngravings(_ ctx: CGContext, clipPath: CGPath, bounds: CGRect, tickColor: CGColor) {
    ctx.saveGState()
    ctx.addPath(clipPath)
    ctx.clip()

    // Subtle astrolabe degree rings & radial sight lines etched onto glass margins
    let center = CGPoint(x: bounds.minX + 42, y: bounds.midY)
    for radius in [CGFloat(56), CGFloat(104), CGFloat(158)] {
        ctx.addArc(center: center, radius: radius, startAngle: -.pi * 0.44, endAngle: .pi * 0.44, clockwise: false)
        ctx.setStrokeColor(tickColor)
        ctx.setLineWidth(0.9)
        ctx.strokePath()
    }
    for deg in stride(from: -50.0, through: 50.0, by: 25.0) {
        let rad = deg * .pi / 180.0
        strokeLine(
            ctx,
            from: CGPoint(x: center.x + cos(rad) * 34, y: center.y + sin(rad) * 34),
            to: CGPoint(x: center.x + cos(rad) * 140, y: center.y + sin(rad) * 140),
            color: tickColor,
            width: 0.65
        )
    }
    ctx.restoreGState()
}

func renderChrome(opaque: Bool) throws -> NSBitmapImageRep {
    let pixelWidth = Int(logicalWidth * scale)
    let pixelHeight = Int(logicalHeight * scale)
    let (bitmap, ctx) = try makeBitmapContext(pixelWidth: pixelWidth, pixelHeight: pixelHeight, scaleFactor: scale)
    defer { NSGraphicsContext.restoreGraphicsState() }

    // Readable smoked-glass backing inside text/typing/channel islands (~0.72) while outer wings/chambers
    // stay translucent (0.55–0.64) and corners/voids remain alpha == 0.
    let frameAlpha: CGFloat = opaque ? 1.0 : 0.94
    let smokedGlassAlpha: CGFloat = opaque ? 1.0 : 0.72
    let chamberAlpha: CGFloat = opaque ? 1.0 : 0.62

    // MARK: - 1. Outer Astrolabe Diamond Frame & Floating Orbital Rings
    // The four rectangular corners of the 1080×760 canvas remain completely alpha == 0.
    // Left faceted astrolabe diamond arm frames the left prow and holds twin open sky portals.
    let leftAstrolabeTruss = polygonPath([
        CGPoint(x: 164, y: 88),
        CGPoint(x: 178, y: 88),
        CGPoint(x: 80, y: 330),
        CGPoint(x: 178, y: 572),
        CGPoint(x: 164, y: 572),
        CGPoint(x: 42, y: 420),
        CGPoint(x: 8, y: 330),
        CGPoint(x: 42, y: 240),
    ])
    fillGradientPath(
        ctx,
        leftAstrolabeTruss,
        start: CGPoint(x: 8, y: 74),
        end: CGPoint(x: 196, y: 586),
        colors: [
            color("#132b32", alpha: frameAlpha),
            color("#071015", alpha: frameAlpha),
            color("#182012", alpha: frameAlpha),
        ],
        locations: [0, 0.5, 1]
    )
    drawHaloStroke(ctx, leftAstrolabeTruss, glowHex: "#3ef7e8", coreHex: "#f7c548", width: 1.1)

    // Punch twin triangular open desktop portals through the left diamond wing (pure alpha == 0!)
    let upperLeftPortal = [
        CGPoint(x: 34, y: 268),
        CGPoint(x: 132, y: 128),
        CGPoint(x: 68, y: 282),
    ]
    clearPolygon(ctx, upperLeftPortal)
    drawHaloStroke(ctx, polygonPath(upperLeftPortal), glowHex: "#3ef7e8", coreHex: "#3ef7e8", width: 0.9)

    let lowerLeftPortal = [
        CGPoint(x: 68, y: 378),
        CGPoint(x: 132, y: 532),
        CGPoint(x: 34, y: 392),
    ]
    clearPolygon(ctx, lowerLeftPortal)
    drawHaloStroke(ctx, polygonPath(lowerLeftPortal), glowHex: "#f7c548", coreHex: "#f7c548", width: 0.9)

    // Floating holographic diamond prow rune bay (x: 16..80, y: 284..376)
    let prowBay = polygonPath([
        CGPoint(x: 16, y: 330),
        CGPoint(x: 46, y: 286),
        CGPoint(x: 78, y: 286),
        CGPoint(x: 78, y: 374),
        CGPoint(x: 46, y: 374),
    ])
    fillGradientPath(
        ctx,
        prowBay,
        start: CGPoint(x: 16, y: 286),
        end: CGPoint(x: 78, y: 374),
        colors: [color("#091920", alpha: chamberAlpha), color("#112c34", alpha: chamberAlpha)]
    )
    drawHaloStroke(ctx, prowBay, glowHex: "#3ef7e8", coreHex: "#3ef7e8", width: 1.0)

    // Floating concentric gold/cyan halo arc hugging open corner air (kept clear of glass text regions)
    drawHaloRingArc(ctx, center: CGPoint(x: 158, y: 204), radius: 146, startAngle: .pi * 0.87, endAngle: .pi * 1.24, glowHex: "#3ef7e8", coreHex: "#f7c548", alpha: opaque ? 0.95 : 0.72, lineWidth: 1.3)
    drawHaloRingArc(ctx, center: CGPoint(x: 158, y: 456), radius: 146, startAngle: .pi * 0.76, endAngle: .pi * 1.13, glowHex: "#f7c548", coreHex: "#3ef7e8", alpha: opaque ? 0.95 : 0.72, lineWidth: 1.3)

    // MARK: - 2. Top Celestial Crown Bridge (x: 190..716, y: 8..88)
    // Open angled diamond crown bridged to the screen hexagon top by twin crystal struts.
    for strutX in [CGFloat(228), CGFloat(620)] {
        let strut = polygonPath([
            CGPoint(x: strutX, y: 58),
            CGPoint(x: strutX + 20, y: 58),
            CGPoint(x: strutX + 12, y: 92),
            CGPoint(x: strutX - 8, y: 92),
        ])
        fillPath(ctx, strut, fill: color("#0d2228", alpha: frameAlpha), stroke: color("#3ef7e8", alpha: 0.72), lineWidth: 0.9)
    }

    let crownHull = polygonPath([
        CGPoint(x: 190, y: 42),
        CGPoint(x: 214, y: 20),
        CGPoint(x: 342, y: 20),
        CGPoint(x: 364, y: 6),    // central astrolabe crown diamond crest
        CGPoint(x: 500, y: 6),
        CGPoint(x: 522, y: 20),
        CGPoint(x: 686, y: 20),
        CGPoint(x: 710, y: 44),
        CGPoint(x: 690, y: 68),
        CGPoint(x: 210, y: 68),
    ])
    fillGradientPath(
        ctx,
        crownHull,
        start: CGPoint(x: 190, y: 6),
        end: CGPoint(x: 710, y: 68),
        colors: [
            color("#0e2026", alpha: frameAlpha),
            color("#071015", alpha: frameAlpha),
            color("#181c11", alpha: frameAlpha),
        ],
        locations: [0, 0.5, 1]
    )
    drawHaloStroke(ctx, crownHull, glowHex: "#3ef7e8", coreHex: "#f7c548", width: 1.1)

    // Traffic light crystalline dock pod (x: 208..298, y: 28..56)
    let dockPod = chamferedRectPath(CGRect(x: 208, y: 28, width: 90, height: 28), tl: 7, tr: 6, br: 6, bl: 7)
    fillPath(ctx, dockPod, fill: color("#081318", alpha: frameAlpha), stroke: color("#f7c548", alpha: 0.78), lineWidth: 1.0)

    // Rotating Astrolabe Medallion Dome (x: 368..496, y: 12..64)
    let medallionChamber = chamferedRectPath(CGRect(x: 360, y: 12, width: 144, height: 52), tl: 10, tr: 10, br: 6, bl: 6)
    fillGradientPath(
        ctx,
        medallionChamber,
        start: CGPoint(x: 360, y: 12),
        end: CGPoint(x: 504, y: 64),
        colors: [color("#071318", alpha: chamberAlpha), color("#19140a", alpha: chamberAlpha)]
    )
    fillPath(ctx, medallionChamber, fill: color("#000000", alpha: 0), stroke: color("#f7c548", alpha: 0.85), lineWidth: 1.1)

    // Telemetry Rune LED Crystal Array (x: 522..628, y: 28..52)
    let ledBay = chamferedRectPath(CGRect(x: 520, y: 26, width: 112, height: 26), tl: 5, tr: 5, br: 5, bl: 5)
    fillPath(ctx, ledBay, fill: color("#060f14", alpha: frameAlpha), stroke: color("#3ef7e8", alpha: 0.70), lineWidth: 1.0)

    // MARK: - 3. Polygon-Clipped Hexagonal `screen` Island (x: 80..736, y: 88..572)
    let screenPoints = [
        CGPoint(x: 164, y: 88),
        CGPoint(x: 694, y: 88),
        CGPoint(x: 736, y: 330),
        CGPoint(x: 694, y: 572),
        CGPoint(x: 164, y: 572),
        CGPoint(x: 80, y: 330),
    ]
    let screenHex = polygonPath(screenPoints)
    // Heavy smoked-obsidian-teal glass fill inside hexagon (base alpha ~0.24 so wallpaper gleams!)
    fillGradientPath(
        ctx,
        screenHex,
        start: CGPoint(x: 80, y: 88),
        end: CGPoint(x: 736, y: 572),
        colors: [
            color("#071319", alpha: smokedGlassAlpha + (opaque ? 0 : 0.04)),
            color("#050a0f", alpha: smokedGlassAlpha),
            color("#09161c", alpha: smokedGlassAlpha + (opaque ? 0 : 0.04)),
        ],
        locations: [0, 0.5, 1]
    )
    drawAstrolabeEngravings(ctx, clipPath: screenHex, bounds: CGRect(x: 80, y: 88, width: 656, height: 484), tickColor: color("#3ef7e8", alpha: 0.14))

    // Double-bevel holographic frame stroke around the hexagon glass prism
    drawHaloStroke(ctx, screenHex, glowHex: "#3ef7e8", coreHex: "#3ef7e8", width: 1.5)
    let innerFacet = polygonPath([
        CGPoint(x: 168, y: 94),
        CGPoint(x: 690, y: 94),
        CGPoint(x: 729, y: 330),
        CGPoint(x: 690, y: 566),
        CGPoint(x: 168, y: 566),
        CGPoint(x: 88, y: 330),
    ])
    fillPath(ctx, innerFacet, fill: color("#000000", alpha: 0), stroke: color("#f7c548", alpha: 0.42), lineWidth: 0.9)

    // MARK: - 4. Open Vertical Void & Twin Luminous Rune Filaments (screen -> RIGHT channels)
    for filamentY in [CGFloat(228), CGFloat(428)] {
        let leftX: CGFloat = 716
        let rightX: CGFloat = 776
        let bar = chamferedRectPath(CGRect(x: leftX, y: filamentY, width: rightX - leftX, height: 6), tl: 2, tr: 2, br: 2, bl: 2)
        fillPath(ctx, bar, fill: color("#102c32", alpha: opaque ? 1.0 : 0.78), stroke: color("#3ef7e8", alpha: 0.85), lineWidth: 0.8)
        strokeLine(ctx, from: CGPoint(x: leftX + 2, y: filamentY + 3), to: CGPoint(x: rightX - 2, y: filamentY + 3), color: color("#f7c548", alpha: 0.92), width: 1.5)
    }

    // MARK: - 5. RIGHT-Side Crystal `channels` Blade (rect: x: 772..1052, y: 112..648)
    // Upper floating spark turret mounted atop the right channels blade (armored drag[1] grip)
    let rightCrest = polygonPath([
        CGPoint(x: 816, y: 66),
        CGPoint(x: 974, y: 66),
        CGPoint(x: 992, y: 110),
        CGPoint(x: 800, y: 110),
    ])
    fillGradientPath(
        ctx,
        rightCrest,
        start: CGPoint(x: 800, y: 66),
        end: CGPoint(x: 992, y: 110),
        colors: [color("#0a181e", alpha: frameAlpha), color("#1b1a0c", alpha: frameAlpha)]
    )
    drawHaloStroke(ctx, rightCrest, glowHex: "#f7c548", coreHex: "#3ef7e8", width: 1.1)

    // Outer faceted crystal armor halo around right channels blade (with sharp crystalline spine notches outside the glass)
    let rightArmorFrame = polygonPath([
        CGPoint(x: 790, y: 106),
        CGPoint(x: 1022, y: 106),
        CGPoint(x: 1062, y: 192),
        CGPoint(x: 1062, y: 318),
        CGPoint(x: 1076, y: 380),  // sharp outer diamond compass crest
        CGPoint(x: 1062, y: 442),
        CGPoint(x: 1062, y: 568),
        CGPoint(x: 1022, y: 654),
        CGPoint(x: 790, y: 654),
        CGPoint(x: 766, y: 568),
        CGPoint(x: 766, y: 192),
    ])
    fillPath(ctx, rightArmorFrame, fill: color("#0b1920", alpha: opaque ? 1.0 : 0.58), stroke: color("#f7c548", alpha: 0.72), lineWidth: 1.2)

    // Channels island polygon (matches skin.json `layout.islands.channels.path`)
    let channelsPoly = polygonPath([
        CGPoint(x: 794, y: 112),
        CGPoint(x: 1020, y: 112),
        CGPoint(x: 1052, y: 192),
        CGPoint(x: 1052, y: 568),
        CGPoint(x: 1020, y: 648),
        CGPoint(x: 794, y: 648),
        CGPoint(x: 772, y: 568),
        CGPoint(x: 772, y: 192),
    ])
    // Clear previous armor behind interior before laying smoked glass so glass transparency stays uniform (~0.72 alpha)
    clearPolygon(ctx, [
        CGPoint(x: 794, y: 112),
        CGPoint(x: 1020, y: 112),
        CGPoint(x: 1052, y: 192),
        CGPoint(x: 1052, y: 568),
        CGPoint(x: 1020, y: 648),
        CGPoint(x: 794, y: 648),
        CGPoint(x: 772, y: 568),
        CGPoint(x: 772, y: 192),
    ])
    fillGradientPath(
        ctx,
        channelsPoly,
        start: CGPoint(x: 772, y: 112),
        end: CGPoint(x: 1052, y: 648),
        colors: [
            color("#08151c", alpha: smokedGlassAlpha + (opaque ? 0 : 0.04)),
            color("#050b10", alpha: smokedGlassAlpha),
            color("#09161b", alpha: smokedGlassAlpha + (opaque ? 0 : 0.04)),
        ],
        locations: [0, 0.5, 1]
    )
    drawHaloStroke(ctx, channelsPoly, glowHex: "#f7c548", coreHex: "#3ef7e8", width: 1.3)

    // Floating concentric gold/cyan halo arc outside the right crystal spine over open air
    drawHaloRingArc(ctx, center: CGPoint(x: 1004, y: 380), radius: 74, startAngle: -.pi * 0.28, endAngle: .pi * 0.28, glowHex: "#f7c548", coreHex: "#3ef7e8", alpha: opaque ? 0.95 : 0.78, lineWidth: 1.2)

    // MARK: - 6. Detached Lower Hex `composer` Island & Compass Keel (y: 596..752)
    // Open 24pt horizontal sky gap (y: 572..596) crossed by two slender rune pylons.
    for pylonX in [CGFloat(250), CGFloat(606)] {
        let pylon = chamferedRectPath(CGRect(x: pylonX, y: 570, width: 10, height: 28), tl: 2, tr: 2, br: 2, bl: 2)
        fillPath(ctx, pylon, fill: color("#0f2830", alpha: frameAlpha), stroke: color("#f7c548", alpha: 0.78), lineWidth: 0.8)
    }

    // Astrolabe ventral keel crystal fin extending beneath composer
    let keelSpire = polygonPath([
        CGPoint(x: 246, y: 718),
        CGPoint(x: 622, y: 718),
        CGPoint(x: 454, y: 752),
        CGPoint(x: 414, y: 752),
    ])
    fillGradientPath(
        ctx,
        keelSpire,
        start: CGPoint(x: 246, y: 718),
        end: CGPoint(x: 622, y: 752),
        colors: [color("#0d2228", alpha: frameAlpha), color("#191b0c", alpha: frameAlpha)]
    )
    drawHaloStroke(ctx, keelSpire, glowHex: "#3ef7e8", coreHex: "#f7c548", width: 1.0)
    strokeLine(ctx, from: CGPoint(x: 292, y: 730), to: CGPoint(x: 576, y: 730), color: color("#3ef7e8", alpha: 0.80), width: 1.5)

    // Composer hex island (`rect: x: 146, y: 596, width: 576, height: 122`)
    let composerPoints = [
        CGPoint(x: 184, y: 596),
        CGPoint(x: 684, y: 596),
        CGPoint(x: 722, y: 657),
        CGPoint(x: 684, y: 718),
        CGPoint(x: 184, y: 718),
        CGPoint(x: 146, y: 657),
    ]
    let composerHex = polygonPath(composerPoints)
    fillGradientPath(
        ctx,
        composerHex,
        start: CGPoint(x: 146, y: 596),
        end: CGPoint(x: 722, y: 718),
        colors: [
            color("#07141a", alpha: smokedGlassAlpha + (opaque ? 0 : 0.04)),
            color("#050b10", alpha: smokedGlassAlpha + (opaque ? 0 : 0.02)),
        ]
    )
    drawHaloStroke(ctx, composerHex, glowHex: "#f7c548", coreHex: "#3ef7e8", width: 1.4)

    return bitmap
}

func renderAstrolabeMedallionSheet() throws -> NSBitmapImageRep {
    let cols = 8
    let rows = 4
    let frameLogicalW: CGFloat = 128
    let frameLogicalH: CGFloat = 52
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

        let center = CGPoint(x: origin.x + 28, y: origin.y + frameLogicalH / 2)
        let outerR: CGFloat = 20
        let innerR: CGFloat = 12

        ctx.saveGState()
        ctx.setFillColor(color("#3ef7e8", alpha: 0.08 + 0.04 * sin(phase)))
        ctx.fillEllipse(in: CGRect(x: center.x - outerR, y: center.y - outerR, width: outerR * 2, height: outerR * 2))

        for arcIndex in 0..<4 {
            let start = phase + CGFloat(arcIndex) * (.pi / 2) + 0.14
            let end = start + (.pi / 2) - 0.30
            ctx.addArc(center: center, radius: outerR, startAngle: start, endAngle: end, clockwise: false)
            ctx.setStrokeColor(color("#f7c548", alpha: 0.92))
            ctx.setLineWidth(1.8)
            ctx.strokePath()
        }

        for arcIndex in 0..<3 {
            let start = -phase * 2.0 + CGFloat(arcIndex) * (.pi * 2 / 3)
            let end = start + (.pi * 2 / 3) * 0.58
            ctx.addArc(center: center, radius: innerR, startAngle: start, endAngle: end, clockwise: false)
            ctx.setStrokeColor(color("#3ef7e8", alpha: 0.95))
            ctx.setLineWidth(1.5)
            ctx.strokePath()
        }

        var pts: [CGPoint] = []
        for k in 0..<4 {
            let a = phase + CGFloat(k) * (.pi / 2)
            pts.append(CGPoint(x: center.x + cos(a) * 5.2, y: center.y + sin(a) * 5.2))
        }
        ctx.addPath(polygonPath(pts))
        ctx.setFillColor(color(index % 2 == 0 ? "#f7c548" : "#3ef7e8", alpha: 0.95))
        ctx.fillPath()
        ctx.restoreGState()

        for bar in 0..<7 {
            let heightNorm = 0.25 + 0.75 * abs(sin(phase + CGFloat(bar) * 0.55))
            let barH = max(5, heightNorm * 28)
            let bx = origin.x + 58 + CGFloat(bar) * 9.0
            let by = origin.y + (frameLogicalH - barH) / 2
            let barRect = CGRect(x: bx, y: by, width: 5, height: barH)
            ctx.setFillColor(color(bar % 2 == 0 ? "#3ef7e8" : "#f7c548", alpha: 0.85))
            ctx.fill(barRect)
        }
    }
    return bitmap
}

func renderRuneSparkSprite() throws -> NSBitmapImageRep {
    let size = 48
    let (bitmap, ctx) = try makeBitmapContext(pixelWidth: size, pixelHeight: size, scaleFactor: 1)
    defer { NSGraphicsContext.restoreGraphicsState() }

    let center = CGPoint(x: CGFloat(size) / 2, y: CGFloat(size) / 2)
    guard let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.96),
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.35),
            CGColor(red: 1, green: 1, blue: 1, alpha: 0.0),
        ] as CFArray,
        locations: [0, 0.45, 1]
    ) else {
        throw NSError(domain: "AetherGlyph", code: 4)
    }
    ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: 22, options: [])

    let diamond = polygonPath([
        CGPoint(x: 24, y: 7),
        CGPoint(x: 37, y: 24),
        CGPoint(x: 24, y: 41),
        CGPoint(x: 11, y: 24),
    ])
    ctx.addPath(diamond)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.96))
    ctx.setLineWidth(2.4)
    ctx.strokePath()

    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: 20, y: 20, width: 8, height: 8))
    return bitmap
}

try writePNG(try renderChrome(opaque: false), to: assetsDir.appendingPathComponent("chrome@2x.png"))
try writePNG(try renderChrome(opaque: true), to: assetsDir.appendingPathComponent("chrome-opaque@2x.png"))
try writePNG(try renderAstrolabeMedallionSheet(), to: assetsDir.appendingPathComponent("aether-medallion.png"))
try writePNG(try renderRuneSparkSprite(), to: assetsDir.appendingPathComponent("rune-glyph.png"))
