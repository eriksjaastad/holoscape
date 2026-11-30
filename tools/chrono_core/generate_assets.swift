#!/usr/bin/env swift

import AppKit
import CoreGraphics
import Foundation

// ChronoCore Asset Generator (Round 7 — Split Chronometer Freeform Architecture)
// Generates 2x Retina baked chrome PNGs (2160x1520 RGBA for 1080x760 logical):
//   - Two sculpted C-shaped chronometer half-rings parted around a wide central
//     alpha==0 void where the rotating gyro reactor core hangs on spider struts.
//   - Left C-half-ring holds the smoked-glass `channels` bay with gear-notched spine.
//   - Right C-half-ring holds the `screen` + `composer` smoked-glass bays + outer
//     escapement gill crescent voids.
// Plus: 32-frame 4x8 centered counter-gyro reactor core sprite sheet (2240x1120)
// and custom 48x48 hexagonal ion ember particle sprite.

let logicalWidth: CGFloat = 1080
let logicalHeight: CGFloat = 760
let scale: CGFloat = 2

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
let repoRoot = scriptURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let assetsDir = repoRoot.appendingPathComponent("Sources/Holoscape/Resources/Skins/ChronoCore/assets", isDirectory: true)

try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)

func color(_ hex: String, alpha: CGFloat = 1) -> CGColor {
    let clean = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    let value = UInt64(clean, radix: 16) ?? 0
    let r = CGFloat((value >> 16) & 0xff) / 255
    let g = CGFloat((value >> 8) & 0xff) / 255
    let b = CGFloat(value & 0xff) / 255
    return CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [r, g, b, alpha])!
}

func makeBitmapContext(pixelWidth: Int, pixelHeight: Int, scaleFactor: CGFloat = 1) throws -> (NSBitmapImageRep, CGContext) {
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
        throw NSError(domain: "ChronoCoreGenerator", code: 1)
    }
    bitmap.size = NSSize(width: CGFloat(pixelWidth) / scaleFactor, height: CGFloat(pixelHeight) / scaleFactor)
    guard let nsContext = NSGraphicsContext(bitmapImageRep: bitmap) else {
        throw NSError(domain: "ChronoCoreGenerator", code: 2)
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsContext
    let ctx = nsContext.cgContext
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

func roundedRectPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func polygonPath(_ points: [CGPoint]) -> CGPath {
    let p = CGMutablePath()
    guard let first = points.first else { return p }
    p.move(to: first)
    for pt in points.dropFirst() { p.addLine(to: pt) }
    p.closeSubpath()
    return p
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

func drawChronoGlow(_ ctx: CGContext, _ cgPath: CGPath, glowHex: String, coreHex: String, width: CGFloat = 1.3) {
    ctx.saveGState()
    ctx.addPath(cgPath)
    ctx.setStrokeColor(color(glowHex, alpha: 0.25))
    ctx.setLineWidth(width * 2.5)
    ctx.strokePath()

    ctx.addPath(cgPath)
    ctx.setStrokeColor(color(coreHex, alpha: 0.92))
    ctx.setLineWidth(width)
    ctx.strokePath()
    ctx.restoreGState()
}

func drawReactorStrut(_ ctx: CGContext, from: CGPoint, to: CGPoint, thickness: CGFloat, hullAlpha: CGFloat, lineHex: String) {
    let dx = to.x - from.x
    let dy = to.y - from.y
    let len = hypot(dx, dy)
    guard len > 0 else { return }
    let nx = (-dy / len) * (thickness / 2)
    let ny = (dx / len) * (thickness / 2)

    let poly = polygonPath([
        CGPoint(x: from.x + nx, y: from.y + ny),
        CGPoint(x: to.x + nx, y: to.y + ny),
        CGPoint(x: to.x - nx, y: to.y - ny),
        CGPoint(x: from.x - nx, y: from.y - ny),
    ])
    fillGradientPath(
        ctx,
        poly,
        start: CGPoint(x: from.x + nx, y: from.y + ny),
        end: CGPoint(x: from.x - nx, y: from.y - ny),
        colors: [
            color("#182824", alpha: hullAlpha),
            color("#091110", alpha: hullAlpha),
            color("#16231e", alpha: hullAlpha),
        ],
        locations: [0, 0.5, 1]
    )
    ctx.addPath(poly)
    ctx.setStrokeColor(color("#2d6955", alpha: 0.85))
    ctx.setLineWidth(1.0)
    ctx.strokePath()

    strokeLine(ctx, from: from, to: to, color: color(lineHex, alpha: 0.35), width: 3.4)
    strokeLine(ctx, from: from, to: to, color: color(lineHex, alpha: 0.92), width: 1.3)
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
    let reactorLensAlpha: CGFloat = opaque ? 0.96 : 0.48
    let reactorCenter = CGPoint(x: 388, y: 380)

    // MARK: 1. Central Reactor Suspension Struts (spanning central open void!)
    let strutTargets: [(CGFloat, CGFloat, String)] = [
        (2.40, 175, "#2bffb8"),   // upper-left to Left C inner face
        (-2.40, 175, "#ffb838"),  // lower-left to Left C inner face
        (0.68, 170, "#ffb838"),   // lower-right to Right C inner face
        (-0.68, 170, "#2bffb8"),  // upper-right to Right C inner face
        (.pi / 2, 260, "#2bffb8"),  // south tension tie? Wait: leave North/South clear!
    ]
    for (idx, item) in strutTargets.enumerated() where idx < 4 {
        let (angle, reach, tint) = item
        let p0 = CGPoint(x: reactorCenter.x + cos(angle) * 56, y: reactorCenter.y + sin(angle) * 56)
        let p1 = CGPoint(x: reactorCenter.x + cos(angle) * reach, y: reactorCenter.y + sin(angle) * reach)
        drawReactorStrut(ctx, from: p0, to: p1, thickness: 15, hullAlpha: hullAlpha, lineHex: tint)
    }

    // MARK: 2. Left C-Half-Ring Hull (`x: 18..364, y: 24..736`) curving generously around central eye
    let leftCPath = CGMutablePath()
    leftCPath.move(to: CGPoint(x: 364, y: 26))
    // Broad horological shoulder curve so upper/lower corners of `channels` (66..286, 164..596) keep >=20pt rim
    leftCPath.addCurve(
        to: CGPoint(x: 20, y: 380),
        control1: CGPoint(x: 78, y: 12),
        control2: CGPoint(x: 18, y: 146)
    )
    leftCPath.addCurve(
        to: CGPoint(x: 364, y: 734),
        control1: CGPoint(x: 18, y: 614),
        control2: CGPoint(x: 78, y: 748)
    )
    leftCPath.addLine(to: CGPoint(x: 364, y: 674))
    leftCPath.addCurve(
        to: CGPoint(x: 298, y: 500),
        control1: CGPoint(x: 294, y: 666),
        control2: CGPoint(x: 314, y: 560)
    )
    leftCPath.addCurve(
        to: CGPoint(x: 298, y: 260),
        control1: CGPoint(x: 252, y: 420),
        control2: CGPoint(x: 252, y: 340)
    )
    leftCPath.addCurve(
        to: CGPoint(x: 364, y: 86),
        control1: CGPoint(x: 314, y: 200),
        control2: CGPoint(x: 294, y: 94)
    )
    leftCPath.closeSubpath()

    fillGradientPath(
        ctx,
        leftCPath,
        start: CGPoint(x: 20, y: 26),
        end: CGPoint(x: 364, y: 734),
        colors: [color("#152421", alpha: hullAlpha), color("#08100f", alpha: hullAlpha), color("#13201c", alpha: hullAlpha)],
        locations: [0, 0.5, 1]
    )
    drawChronoGlow(ctx, leftCPath, glowHex: "#2bffb8", coreHex: "#2bffb8", width: 1.5)

    // Left C skeleton-watch crescent cutouts strictly concentric inside Left C rim
    for notchRect in [
        CGRect(x: 192, y: 66, width: 92, height: 24),
        CGRect(x: 192, y: 670, width: 92, height: 24),
        CGRect(x: 30, y: 264, width: 14, height: 74),
        CGRect(x: 30, y: 422, width: 14, height: 74),
    ] {
        let notch = roundedRectPath(notchRect, radius: 7)
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        ctx.addPath(notch)
        ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(notch)
        ctx.setStrokeColor(color("#ffb838", alpha: 0.85))
        ctx.setLineWidth(1.15)
        ctx.strokePath()
    }

    // Left `channels` smoked-glass bay nestled strictly inside Left C-ring
    let channelsBayRect = CGRect(x: 54, y: 154, width: 244, height: 452)
    let channelsBay = roundedRectPath(channelsBayRect, radius: 42)
    ctx.saveGState()
    ctx.setBlendMode(.clear)
    ctx.addPath(channelsBay)
    ctx.fillPath()
    ctx.restoreGState()
    fillPath(ctx, channelsBay, fill: color("#060c0c", alpha: glassAlpha))
    drawChronoGlow(ctx, roundedRectPath(CGRect(x: 56, y: 156, width: 240, height: 448), radius: 40), glowHex: "#ffb838", coreHex: "#2bffb8", width: 1.4)

    // MARK: 3. Right C-Half-Ring Hull (`x: 412..1064, y: 24..736`) opposing across top/bottom split!
    let rightCPath = CGMutablePath()
    rightCPath.move(to: CGPoint(x: 414, y: 26))
    rightCPath.addCurve(
        to: CGPoint(x: 1062, y: 380),
        control1: CGPoint(x: 985, y: 8),
        control2: CGPoint(x: 1062, y: 112)
    )
    rightCPath.addCurve(
        to: CGPoint(x: 414, y: 734),
        control1: CGPoint(x: 1062, y: 648),
        control2: CGPoint(x: 985, y: 752)
    )
    rightCPath.addLine(to: CGPoint(x: 414, y: 674))
    rightCPath.addCurve(
        to: CGPoint(x: 478, y: 500),
        control1: CGPoint(x: 478, y: 662),
        control2: CGPoint(x: 478, y: 554)
    )
    rightCPath.addCurve(
        to: CGPoint(x: 478, y: 260),
        control1: CGPoint(x: 518, y: 420),
        control2: CGPoint(x: 518, y: 340)
    )
    rightCPath.addCurve(
        to: CGPoint(x: 414, y: 86),
        control1: CGPoint(x: 478, y: 206),
        control2: CGPoint(x: 478, y: 98)
    )
    rightCPath.closeSubpath()

    fillGradientPath(
        ctx,
        rightCPath,
        start: CGPoint(x: 414, y: 26),
        end: CGPoint(x: 1062, y: 734),
        colors: [color("#13211e", alpha: hullAlpha), color("#070e0d", alpha: hullAlpha), color("#17201b", alpha: hullAlpha)],
        locations: [0, 0.5, 1]
    )
    drawChronoGlow(ctx, rightCPath, glowHex: "#ffb838", coreHex: "#2bffb8", width: 1.5)

    // Right skeleton-watch movement cutouts strictly concentric inside outer bezel (12pt+ solid wall!)
    for portRect in [
        CGRect(x: 1012, y: 238, width: 18, height: 98),
        CGRect(x: 1012, y: 424, width: 18, height: 98),
        CGRect(x: 520, y: 688, width: 230, height: 22),
    ] {
        let port = roundedRectPath(portRect, radius: 9)
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        ctx.addPath(port)
        ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(port)
        ctx.setStrokeColor(color("#2bffb8", alpha: 0.85))
        ctx.setLineWidth(1.2)
        ctx.strokePath()
    }

    // Subtle horological index ticks etched along the Right C outer arc (clipped cleanly inside rightCPath)
    ctx.saveGState()
    ctx.addPath(rightCPath)
    ctx.clip()
    for i in 0..<24 {
        let a = -.pi * 0.42 + CGFloat(i) * (.pi * 0.84 / 23)
        let center = CGPoint(x: 700, y: 380)
        strokeLine(
            ctx,
            from: CGPoint(x: center.x + cos(a) * 320, y: center.y + sin(a) * 320),
            to: CGPoint(x: center.x + cos(a) * 365, y: center.y + sin(a) * 365),
            color: color(i % 4 == 0 ? "#ffb838" : "#2bffb8", alpha: 0.32),
            width: i % 4 == 0 ? 1.5 : 0.9
        )
    }
    ctx.restoreGState()

    // Right `screen` + `composer` smoked-glass bays (comfortable bezel clearance on right!)
    let screenBayRect = CGRect(x: 484, y: 110, width: 498, height: 400)
    let screenBay = roundedRectPath(screenBayRect, radius: 40)
    let composerBayRect = CGRect(x: 484, y: 514, width: 472, height: 142)
    let composerBay = roundedRectPath(composerBayRect, radius: 42)

    for bay in [screenBay, composerBay] {
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        ctx.addPath(bay)
        ctx.fillPath()
        ctx.restoreGState()
    }

    fillPath(ctx, screenBay, fill: color("#060b0b", alpha: glassAlpha))
    drawChronoGlow(ctx, roundedRectPath(CGRect(x: 486, y: 112, width: 494, height: 396), radius: 38), glowHex: "#2bffb8", coreHex: "#2bffb8", width: 1.5)

    fillPath(ctx, composerBay, fill: color("#080d0c", alpha: composerGlassAlpha))
    drawChronoGlow(ctx, roundedRectPath(CGRect(x: 486, y: 516, width: 468, height: 138), radius: 40), glowHex: "#ffb838", coreHex: "#2bffb8", width: 1.4)

    // Upper-Right Escapement Lug: Traffic-Light Dock + Phased Reactor LED Bay
    let dockPad = roundedRectPath(CGRect(x: 504, y: 50, width: 88, height: 32), radius: 10)
    fillPath(ctx, dockPad, fill: color("#08100e", alpha: 1.0), stroke: color("#ffb838", alpha: 0.85), lineWidth: 1.1)

    let ledHousing = roundedRectPath(CGRect(x: 616, y: 54, width: 256, height: 24), radius: 8)
    fillPath(ctx, ledHousing, fill: color("#060b0a", alpha: 0.96), stroke: color("#2bffb8", alpha: 0.72), lineWidth: 1.0)

    // MARK: 4. Suspended Central Reactor Ring Pod (`C_reactor = (388, 380)`)
    let reactorOuterR: CGFloat = 72
    let reactorLensR: CGFloat = 56
    let reactorOuter = CGRect(x: reactorCenter.x - reactorOuterR, y: reactorCenter.y - reactorOuterR, width: reactorOuterR * 2, height: reactorOuterR * 2)
    let reactorLens = CGRect(x: reactorCenter.x - reactorLensR, y: reactorCenter.y - reactorLensR, width: reactorLensR * 2, height: reactorLensR * 2)

    fillGradientPath(
        ctx,
        CGPath(ellipseIn: reactorOuter, transform: nil),
        start: CGPoint(x: reactorOuter.minX, y: reactorOuter.minY),
        end: CGPoint(x: reactorOuter.maxX, y: reactorOuter.maxY),
        colors: [color("#192c26", alpha: hullAlpha), color("#0a1412", alpha: hullAlpha)]
    )
    ctx.setStrokeColor(color("#ffb838", alpha: 0.92))
    ctx.setLineWidth(2.0)
    ctx.strokeEllipse(in: reactorOuter)

    // Escapement compass ticks around outer suspended reactor bezel
    for i in 0..<24 {
        let a = CGFloat(i) * (.pi * 2 / 24)
        let r0 = reactorLensR + 3
        let r1 = reactorOuterR - 3
        strokeLine(
            ctx,
            from: CGPoint(x: reactorCenter.x + cos(a) * r0, y: reactorCenter.y + sin(a) * r0),
            to: CGPoint(x: reactorCenter.x + cos(a) * r1, y: reactorCenter.y + sin(a) * r1),
            color: color(i % 2 == 0 ? "#2bffb8" : "#ffb838", alpha: 0.85),
            width: i % 6 == 0 ? 2.0 : 1.0
        )
    }

    // Clear central lens and fill translucent crystal aperture behind animated `chrono-core-ring` sprite
    ctx.saveGState()
    ctx.setBlendMode(.clear)
    ctx.fillEllipse(in: reactorLens)
    ctx.restoreGState()
    ctx.setFillColor(color("#050d0c", alpha: reactorLensAlpha))
    ctx.fillEllipse(in: reactorLens)
    ctx.setStrokeColor(color("#2bffb8", alpha: 0.9))
    ctx.setLineWidth(1.5)
    ctx.strokeEllipse(in: reactorLens)

    return bitmap
}

func renderChronoCoreRingSpriteSheet() throws -> NSBitmapImageRep {
    // Centered 140x140 (280x280 @2x) concentric rotating horological gyro core (4x8 = 32 frames)
    let cols = 8
    let rows = 4
    let cellW = 280
    let cellH = 280
    let totalW = cols * cellW
    let totalH = rows * cellH

    let (bitmap, ctx) = try makeBitmapContext(pixelWidth: totalW, pixelHeight: totalH)
    defer { NSGraphicsContext.restoreGraphicsState() }

    let totalFrames = cols * rows
    for frame in 0..<totalFrames {
        let col = frame % cols
        let row = frame / cols
        let cellRect = CGRect(x: CGFloat(col * cellW), y: CGFloat(row * cellH), width: CGFloat(cellW), height: CGFloat(cellH))
        ctx.saveGState()
        ctx.clip(to: cellRect)

        let t = CGFloat(frame) / CGFloat(totalFrames)
        let angle1 = t * .pi * 2
        let angle2 = -t * .pi * 2 * 2
        let angle3 = t * .pi * 2 * 3
        let pulse = 0.68 + 0.32 * sin(angle1 * 2)
        let center = CGPoint(x: cellRect.midX, y: cellRect.midY)

        // Glowing central reactor plasma sphere
        if let radial = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [
                color("#ffffff", alpha: 0.95 * pulse),
                color("#2bffb8", alpha: 0.72 * pulse),
                color("#ffb838", alpha: 0.25 * pulse),
                color("#2bffb8", alpha: 0.0),
            ] as CFArray,
            locations: [0, 0.28, 0.6, 1]
        ) {
            ctx.drawRadialGradient(radial, startCenter: center, startRadius: 0, endCenter: center, endRadius: 88, options: [])
        }

        // Outer mint escapement arcs (r = 104)
        for seg in 0..<4 {
            let start = angle1 + CGFloat(seg) * (.pi / 2)
            let end = start + .pi * 0.34
            ctx.beginPath()
            ctx.addArc(center: center, radius: 104, startAngle: start, endAngle: end, clockwise: false)
            ctx.setStrokeColor(color("#2bffb8", alpha: 0.94))
            ctx.setLineWidth(6.0)
            ctx.strokePath()
        }

        // Mid counter-rotating solar-amber chronometer ring (r = 74)
        for seg in 0..<3 {
            let start = angle2 + CGFloat(seg) * (.pi * 2 / 3)
            let end = start + .pi * 0.44
            ctx.beginPath()
            ctx.addArc(center: center, radius: 74, startAngle: start, endAngle: end, clockwise: false)
            ctx.setStrokeColor(color("#ffb838", alpha: 0.94))
            ctx.setLineWidth(5.0)
            ctx.strokePath()
        }

        // Inner fast balance caliper ticks (r = 46)
        for tick in 0..<6 {
            let a = angle3 + CGFloat(tick) * (.pi / 3)
            strokeLine(
                ctx,
                from: CGPoint(x: center.x + cos(a) * 34, y: center.y + sin(a) * 34),
                to: CGPoint(x: center.x + cos(a) * 52, y: center.y + sin(a) * 52),
                color: color("#ffffff", alpha: 0.9),
                width: 3.0
            )
        }

        ctx.restoreGState()
    }
    return bitmap
}

func renderIonEmberSprite() throws -> NSBitmapImageRep {
    let size = 48
    let (bitmap, ctx) = try makeBitmapContext(pixelWidth: size, pixelHeight: size)
    defer { NSGraphicsContext.restoreGraphicsState() }

    let center = CGPoint(x: 24, y: 24)
    if let radial = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [color("#ffffff", alpha: 0.95), color("#ffffff", alpha: 0.3), color("#ffffff", alpha: 0.0)] as CFArray,
        locations: [0, 0.4, 1]
    ) {
        ctx.drawRadialGradient(radial, startCenter: center, startRadius: 0, endCenter: center, endRadius: 21, options: [])
    }

    var hexPoints: [CGPoint] = []
    for i in 0..<6 {
        let angle = CGFloat(i) * (.pi / 3) - .pi / 6
        let r: CGFloat = (i % 2 == 0) ? 14 : 11
        hexPoints.append(CGPoint(x: 24 + cos(angle) * r, y: 24 + sin(angle) * r))
    }
    fillPath(ctx, polygonPath(hexPoints), fill: color("#ffffff", alpha: 0.95))
    return bitmap
}

func write(_ bitmap: NSBitmapImageRep, to url: URL) throws {
    guard let data = bitmap.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "ChronoCoreGenerator", code: 3)
    }
    try data.write(to: url)
    print("wrote \(url.path) (\(bitmap.pixelsWide)x\(bitmap.pixelsHigh))")
}

try write(try renderChrome(opaque: false), to: assetsDir.appendingPathComponent("chrome@2x.png"))
try write(try renderChrome(opaque: true), to: assetsDir.appendingPathComponent("chrome-opaque@2x.png"))
try write(try renderChronoCoreRingSpriteSheet(), to: assetsDir.appendingPathComponent("chrono-core-ring.png"))
try write(try renderIonEmberSprite(), to: assetsDir.appendingPathComponent("ion-ember.png"))
