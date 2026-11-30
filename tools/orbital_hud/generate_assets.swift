#!/usr/bin/env swift

import AppKit
import CoreGraphics
import Foundation

// OrbitalHUD Asset Generator (Round 7 — Planet + Moon Freeform Architecture)
// Generates 2x Retina baked chrome PNGs (2160x1600 RGBA for 1080x800 logical):
//   - Large circular Planet disc (760pt diameter) with outer gyro ring hull,
//     radial suspension struts, four huge see-through crescent cutouts (alpha == 0),
//     rounded inscribed smoked-glass screen bay, and curved lower composer capsule.
//   - Detached left stadium Moon pod for channels/launcher, connected across open
//     void by twin fiber-optic tether struts and framed by a moon crescent halo.
// Plus: 32-frame 4x8 orbital radar sprite sheet and 48x48 plasma star particle sprite.

let logicalWidth: CGFloat = 1080
let logicalHeight: CGFloat = 800
let scale: CGFloat = 2

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
let repoRoot = scriptURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let skinDir = repoRoot.appendingPathComponent("Sources/Holoscape/Resources/Skins/OrbitalHUD")
let assetsDir = skinDir.appendingPathComponent("assets")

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
        throw NSError(domain: "OrbitalHUDGenerator", code: 1)
    }
    bitmap.size = NSSize(width: CGFloat(pixelWidth) / scaleFactor, height: CGFloat(pixelHeight) / scaleFactor)
    guard let nsContext = NSGraphicsContext(bitmapImageRep: bitmap) else {
        throw NSError(domain: "OrbitalHUDGenerator", code: 2)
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

func drawHudStrut(_ ctx: CGContext, from: CGPoint, to: CGPoint, thickness: CGFloat, hullAlpha: CGFloat, lineHex: String) {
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
            color("#18253a", alpha: hullAlpha),
            color("#0b1220", alpha: hullAlpha),
            color("#162338", alpha: hullAlpha),
        ],
        locations: [0, 0.5, 1]
    )
    ctx.addPath(poly)
    ctx.setStrokeColor(color("#2d4a70", alpha: 0.9))
    ctx.setLineWidth(1.0)
    ctx.strokePath()

    // Glowing fiber-optic core along center axis
    strokeLine(ctx, from: from, to: to, color: color(lineHex, alpha: 0.32), width: 3.4)
    strokeLine(ctx, from: from, to: to, color: color(lineHex, alpha: 0.92), width: 1.2)
}

func ringArcBand(center: CGPoint, innerR: CGFloat, outerR: CGFloat, startAngle: CGFloat, endAngle: CGFloat) -> CGPath {
    let p = CGMutablePath()
    p.addArc(center: center, radius: outerR, startAngle: startAngle, endAngle: endAngle, clockwise: false)
    p.addArc(center: center, radius: innerR, startAngle: endAngle, endAngle: startAngle, clockwise: true)
    p.closeSubpath()
    return p
}

func drawGlowStroke(_ ctx: CGContext, _ cgPath: CGPath, glowHex: String, coreHex: String, width: CGFloat = 1.2) {
    ctx.saveGState()
    ctx.addPath(cgPath)
    ctx.setStrokeColor(color(glowHex, alpha: 0.28))
    ctx.setLineWidth(width * 2.6)
    ctx.strokePath()

    ctx.addPath(cgPath)
    ctx.setStrokeColor(color(coreHex, alpha: 0.9))
    ctx.setLineWidth(width)
    ctx.strokePath()
    ctx.restoreGState()
}

func renderChrome(opaque: Bool) throws -> NSBitmapImageRep {
    let (bitmap, ctx) = try makeBitmapContext(
        pixelWidth: Int(logicalWidth * scale),
        pixelHeight: Int(logicalHeight * scale),
        scaleFactor: scale
    )
    defer { NSGraphicsContext.restoreGraphicsState() }

    let glassAlpha: CGFloat = opaque ? 0.98 : 0.74
    let composerGlassAlpha: CGFloat = opaque ? 0.98 : 0.76
    let hullAlpha: CGFloat = opaque ? 1.0 : 0.96

    let planetCenter = CGPoint(x: 684, y: 400)
    let planetOuterR: CGFloat = 380
    let planetInnerR: CGFloat = 356

    let screenGlassRect = CGRect(x: 422, y: 152, width: 524, height: 372)
    let screenShell = roundedRectPath(screenGlassRect, radius: 40)
    let composerGlassRect = CGRect(x: 462, y: 534, width: 444, height: 140)
    let composerShell = roundedRectPath(composerGlassRect, radius: 44)
    let moonRect = CGRect(x: 22, y: 110, width: 264, height: 572)
    let moonHull = roundedRectPath(moonRect, radius: 48)

    // MARK: 1. Tether Struts & Planet Suspension Spokes (underneath hulls)
    // Moon ↔ Planet dual tether conduits across open space (x = 276..430)
    drawHudStrut(ctx, from: CGPoint(x: 274, y: 278), to: CGPoint(x: 444, y: 244), thickness: 18, hullAlpha: hullAlpha, lineHex: "#38f2ff")
    drawHudStrut(ctx, from: CGPoint(x: 274, y: 514), to: CGPoint(x: 444, y: 548), thickness: 18, hullAlpha: hullAlpha, lineHex: "#9d6bff")

    // Radial Planet gimbal struts crossing the open crescent voids
    let spokeAngles: [(CGFloat, String)] = [
        (0.55, "#38f2ff"),   // lower-right
        (2.59, "#9d6bff"),   // lower-left
        (-0.55, "#9d6bff"),  // upper-right
        (-2.59, "#38f2ff"),  // upper-left
        (0.0, "#38f2ff"),    // east equatorial
        (.pi, "#38f2ff"),    // west equatorial
    ]
    for (angle, tint) in spokeAngles {
        let p0 = CGPoint(x: planetCenter.x + cos(angle) * 200, y: planetCenter.y + sin(angle) * 200)
        let p1 = CGPoint(x: planetCenter.x + cos(angle) * (planetInnerR + 6), y: planetCenter.y + sin(angle) * (planetInnerR + 6))
        drawHudStrut(ctx, from: p0, to: p1, thickness: 14, hullAlpha: hullAlpha, lineHex: tint)
    }

    // Dual optical pillars linking screen base (y=524) to composer top (y=534) & composer bottom to chin pod
    drawHudStrut(ctx, from: CGPoint(x: 534, y: 520), to: CGPoint(x: 534, y: 538), thickness: 20, hullAlpha: hullAlpha, lineHex: "#38f2ff")
    drawHudStrut(ctx, from: CGPoint(x: 834, y: 520), to: CGPoint(x: 834, y: 538), thickness: 20, hullAlpha: hullAlpha, lineHex: "#9d6bff")
    drawHudStrut(ctx, from: CGPoint(x: 584, y: 670), to: CGPoint(x: 584, y: 690), thickness: 16, hullAlpha: hullAlpha, lineHex: "#38f2ff")
    drawHudStrut(ctx, from: CGPoint(x: 784, y: 670), to: CGPoint(x: 784, y: 690), thickness: 16, hullAlpha: hullAlpha, lineHex: "#9d6bff")

    // MARK: 2. Outer Planet Gyro Ring (760pt diameter)
    let ringBand = ringArcBand(center: planetCenter, innerR: planetInnerR, outerR: planetOuterR, startAngle: 0, endAngle: .pi * 2)
    fillGradientPath(
        ctx,
        ringBand,
        start: CGPoint(x: planetCenter.x, y: planetCenter.y - planetOuterR),
        end: CGPoint(x: planetCenter.x, y: planetCenter.y + planetOuterR),
        colors: [
            color("#18253b", alpha: hullAlpha),
            color("#0b1220", alpha: hullAlpha),
            color("#151933", alpha: hullAlpha),
        ],
        locations: [0, 0.5, 1]
    )

    ctx.saveGState()
    ctx.addPath(ringBand)
    ctx.clip()
    ctx.setStrokeColor(color("#9d6bff", alpha: 0.9))
    ctx.setLineWidth(2.4)
    ctx.strokeEllipse(in: CGRect(
        x: planetCenter.x - planetOuterR + 1,
        y: planetCenter.y - planetOuterR + 1,
        width: (planetOuterR - 1) * 2,
        height: (planetOuterR - 1) * 2
    ))
    ctx.setStrokeColor(color("#38f2ff", alpha: 0.92))
    ctx.setLineWidth(2.2)
    ctx.strokeEllipse(in: CGRect(
        x: planetCenter.x - planetInnerR - 1,
        y: planetCenter.y - planetInnerR - 1,
        width: (planetInnerR + 1) * 2,
        height: (planetInnerR + 1) * 2
    ))

    for deg in stride(from: 0, to: 360, by: 6) {
        let rad = CGFloat(deg) * .pi / 180
        let major = deg % 30 == 0
        let r0 = planetInnerR + (major ? 3 : 7)
        let r1 = planetOuterR - (major ? 3 : 8)
        strokeLine(
            ctx,
            from: CGPoint(x: planetCenter.x + cos(rad) * r0, y: planetCenter.y + sin(rad) * r0),
            to: CGPoint(x: planetCenter.x + cos(rad) * r1, y: planetCenter.y + sin(rad) * r1),
            color: color(major ? "#38f2ff" : "#5e7fa8", alpha: major ? 0.85 : 0.4),
            width: major ? 1.6 : 0.9
        )
    }
    ctx.restoreGState()

    // Outer orbital thruster caliper fins
    let cardinalSectors: [(CGFloat, CGFloat, String)] = [
        (-.pi / 2 - 0.18, -.pi / 2 + 0.18, "#38f2ff"),
        (-.pi / 2 + .pi - 0.22, -.pi / 2 + .pi + 0.22, "#38f2ff"),
        (-0.22, 0.22, "#9d6bff"),
    ]
    for (a0, a1, accent) in cardinalSectors {
        let fin = ringArcBand(center: planetCenter, innerR: planetOuterR - 4, outerR: planetOuterR + 12, startAngle: a0, endAngle: a1)
        fillPath(ctx, fin, fill: color("#121c30", alpha: hullAlpha), stroke: color(accent, alpha: 0.9), lineWidth: 1.3)
    }

    // MARK: 3. Planet Upper Helm Bridge (Arc-clipped strictly inside inner ring)
    ctx.saveGState()
    let innerDiskClip = CGPath(ellipseIn: CGRect(
        x: planetCenter.x - planetInnerR - 2,
        y: planetCenter.y - planetInnerR - 2,
        width: (planetInnerR + 2) * 2,
        height: (planetInnerR + 2) * 2
    ), transform: nil)
    ctx.addPath(innerDiskClip)
    ctx.clip()

    let helmPod = roundedRectPath(CGRect(x: 492, y: 42, width: 384, height: 106), radius: 36)
    fillGradientPath(
        ctx,
        helmPod,
        start: CGPoint(x: 492, y: 42),
        end: CGPoint(x: 876, y: 148),
        colors: [color("#152238", alpha: hullAlpha), color("#0c1424", alpha: hullAlpha)]
    )
    drawGlowStroke(ctx, helmPod, glowHex: "#38f2ff", coreHex: "#38f2ff", width: 1.2)

    // Solid traffic-light dock pad + radar bay inside helm
    let dockBezel = roundedRectPath(CGRect(x: 520, y: 74, width: 88, height: 32), radius: 10)
    fillPath(ctx, dockBezel, fill: color("#09111e", alpha: 1.0), stroke: color("#38f2ff", alpha: 0.85), lineWidth: 1.2)

    let radarHousing = roundedRectPath(CGRect(x: 626, y: 60, width: 196, height: 74), radius: 14)
    fillPath(ctx, radarHousing, fill: color("#08101c", alpha: 0.94), stroke: color("#9d6bff", alpha: 0.85), lineWidth: 1.2)

    // Small helm pillars descending cleanly to screen top rim (y=146..158)
    drawHudStrut(ctx, from: CGPoint(x: 560, y: 144), to: CGPoint(x: 560, y: 162), thickness: 18, hullAlpha: hullAlpha, lineHex: "#38f2ff")
    drawHudStrut(ctx, from: CGPoint(x: 808, y: 144), to: CGPoint(x: 808, y: 162), thickness: 18, hullAlpha: hullAlpha, lineHex: "#9d6bff")

    // Lower Thruster Chin (cleanly separated below composer at y=686..756)
    let chinPod = roundedRectPath(CGRect(x: 560, y: 686, width: 248, height: 70), radius: 28)
    fillGradientPath(
        ctx,
        chinPod,
        start: CGPoint(x: 560, y: 686),
        end: CGPoint(x: 808, y: 756),
        colors: [color("#0d1526", alpha: hullAlpha), color("#17233a", alpha: hullAlpha)]
    )
    drawGlowStroke(ctx, chinPod, glowHex: "#9d6bff", coreHex: "#38f2ff", width: 1.2)

    let chinLedBay = roundedRectPath(CGRect(x: 590, y: 698, width: 188, height: 24), radius: 8)
    fillPath(ctx, chinLedBay, fill: color("#070c16", alpha: 0.96), stroke: color("#38f2ff", alpha: 0.65), lineWidth: 1.0)
    ctx.restoreGState()

    // External Moon Top Crown Crest (solid drag grip strictly above Moon glass bay)
    let moonCrown = roundedRectPath(CGRect(x: 94, y: 94, width: 120, height: 22), radius: 8)
    fillGradientPath(
        ctx,
        moonCrown,
        start: CGPoint(x: 94, y: 94),
        end: CGPoint(x: 214, y: 116),
        colors: [color("#1d2e4c", alpha: hullAlpha), color("#0f192d", alpha: hullAlpha)]
    )
    drawGlowStroke(ctx, moonCrown, glowHex: "#38f2ff", coreHex: "#38f2ff", width: 1.1)

    // MARK: 4. Planet Screen & Composer Smoked-Glass Bays (clear spokes underneath first!)
    for bayPath in [screenShell, composerShell, moonHull] {
        ctx.saveGState()
        ctx.setBlendMode(.clear)
        ctx.addPath(bayPath)
        ctx.fillPath()
        ctx.restoreGState()
    }

    // Screen bay
    fillPath(ctx, screenShell, fill: color("#070c17", alpha: glassAlpha))
    let screenOuterRim = roundedRectPath(CGRect(x: 424, y: 154, width: 520, height: 368), radius: 38)
    drawGlowStroke(ctx, screenOuterRim, glowHex: "#38f2ff", coreHex: "#5bf5ff", width: 1.6)
    ctx.addPath(roundedRectPath(CGRect(x: 428, y: 158, width: 512, height: 360), radius: 34))
    ctx.setStrokeColor(color("#9d6bff", alpha: 0.45))
    ctx.setLineWidth(1.0)
    ctx.strokePath()

    // Composer curved capsule
    fillPath(ctx, composerShell, fill: color("#090f1d", alpha: composerGlassAlpha))
    let composerRim = roundedRectPath(CGRect(x: 465, y: 537, width: 438, height: 134), radius: 41)
    drawGlowStroke(ctx, composerRim, glowHex: "#9d6bff", coreHex: "#38f2ff", width: 1.5)

    // MARK: 5. Left Sculpted Moon Pod (`channels`) + Outer Moon Crescent Arc
    // Outer eccentric crescent arc orbiting strictly OUTSIDE left edge of Moon across open air gap
    let moonArcCenter = CGPoint(x: 344, y: 396)
    let moonHalo = ringArcBand(center: moonArcCenter, innerR: 332, outerR: 342, startAngle: .pi * 0.912, endAngle: .pi * 1.088)
    fillPath(ctx, moonHalo, fill: color("#142138", alpha: hullAlpha), stroke: color("#9d6bff", alpha: 0.9), lineWidth: 1.2)
    drawHudStrut(ctx, from: CGPoint(x: 11, y: 318), to: CGPoint(x: 24, y: 318), thickness: 9, hullAlpha: hullAlpha, lineHex: "#9d6bff")
    drawHudStrut(ctx, from: CGPoint(x: 11, y: 474), to: CGPoint(x: 24, y: 474), thickness: 9, hullAlpha: hullAlpha, lineHex: "#38f2ff")

    // Main Moon glass hull (concentric around channels: x 32..276, y 120..672, corner 38)
    fillPath(ctx, moonHull, fill: color("#080f1c", alpha: glassAlpha))

    let moonOuterRim = roundedRectPath(CGRect(x: 24, y: 112, width: 260, height: 568), radius: 46)
    drawGlowStroke(ctx, moonOuterRim, glowHex: "#38f2ff", coreHex: "#38f2ff", width: 1.5)
    ctx.addPath(roundedRectPath(CGRect(x: 29, y: 117, width: 250, height: 558), radius: 41))
    ctx.setStrokeColor(color("#9d6bff", alpha: 0.55))
    ctx.setLineWidth(1.0)
    ctx.strokePath()

    return bitmap
}

func renderOrbitalRadarSpriteSheet() throws -> NSBitmapImageRep {
    let cols = 8
    let rows = 4
    let cellW = 256
    let cellH = 96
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

        let radarCenter = CGPoint(x: cellRect.minX + 52, y: cellRect.midY)
        let maxRadius: CGFloat = 38

        for r in [CGFloat(12), CGFloat(24), maxRadius] {
            ctx.setStrokeColor(color("#38f2ff", alpha: r == maxRadius ? 0.55 : 0.28))
            ctx.setLineWidth(r == maxRadius ? 1.5 : 1.0)
            ctx.strokeEllipse(in: CGRect(x: radarCenter.x - r, y: radarCenter.y - r, width: r * 2, height: r * 2))
        }

        strokeLine(ctx, from: CGPoint(x: radarCenter.x - maxRadius - 4, y: radarCenter.y), to: CGPoint(x: radarCenter.x + maxRadius + 4, y: radarCenter.y), color: color("#38f2ff", alpha: 0.25), width: 1)
        strokeLine(ctx, from: CGPoint(x: radarCenter.x, y: radarCenter.y - maxRadius - 4), to: CGPoint(x: radarCenter.x, y: radarCenter.y + maxRadius + 4), color: color("#38f2ff", alpha: 0.25), width: 1)

        let angle = (CGFloat(frame) / CGFloat(totalFrames)) * (.pi * 2)
        for trail in 0..<6 {
            let trailAngle = angle - CGFloat(trail) * 0.14
            let alpha = 0.55 - CGFloat(trail) * 0.085
            ctx.beginPath()
            ctx.move(to: radarCenter)
            ctx.addArc(center: radarCenter, radius: maxRadius - 1, startAngle: trailAngle - 0.14, endAngle: trailAngle, clockwise: false)
            ctx.closePath()
            ctx.setFillColor(color(trail < 2 ? "#38f2ff" : "#9d6bff", alpha: alpha))
            ctx.fillPath()
        }

        let tip = CGPoint(x: radarCenter.x + cos(angle) * maxRadius, y: radarCenter.y + sin(angle) * maxRadius)
        strokeLine(ctx, from: radarCenter, to: tip, color: color("#d6fbff", alpha: 0.95), width: 2.0)

        let blips: [(CGFloat, CGFloat)] = [(0.9, 20), (2.7, 29), (4.6, 17)]
        for (blipAngle, dist) in blips {
            let diff = abs(atan2(sin(angle - blipAngle), cos(angle - blipAngle)))
            let blipAlpha = max(0.18, 1.0 - diff * 0.65)
            let bx = radarCenter.x + cos(blipAngle) * dist
            let by = radarCenter.y + sin(blipAngle) * dist
            ctx.setFillColor(color("#9d6bff", alpha: blipAlpha))
            ctx.fillEllipse(in: CGRect(x: bx - 3, y: by - 3, width: 6, height: 6))
        }

        let barBaseX = cellRect.minX + 106
        for bar in 0..<10 {
            let phase = (CGFloat(frame) / CGFloat(totalFrames)) * .pi * 2 + CGFloat(bar) * 0.55
            let h = 10 + (0.5 + 0.5 * sin(phase)) * 46
            let bx = barBaseX + CGFloat(bar) * 14
            let by = cellRect.maxY - 18 - h
            let barColor = (bar % 3 == 0) ? color("#9d6bff", alpha: 0.85) : color("#38f2ff", alpha: 0.85)
            ctx.setFillColor(barColor)
            ctx.fill(CGRect(x: bx, y: by, width: 8, height: h))
        }

        ctx.restoreGState()
    }
    return bitmap
}

func renderPlasmaSparkSprite() throws -> NSBitmapImageRep {
    let size = 48
    let (bitmap, ctx) = try makeBitmapContext(pixelWidth: size, pixelHeight: size)
    defer { NSGraphicsContext.restoreGraphicsState() }

    let center = CGPoint(x: 24, y: 24)
    if let radial = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [color("#ffffff", alpha: 0.95), color("#ffffff", alpha: 0.35), color("#ffffff", alpha: 0.0)] as CFArray,
        locations: [0, 0.35, 1]
    ) {
        ctx.drawRadialGradient(radial, startCenter: center, startRadius: 0, endCenter: center, endRadius: 22, options: [])
    }

    let flare = polygonPath([
        CGPoint(x: 24, y: 3),
        CGPoint(x: 28, y: 20),
        CGPoint(x: 45, y: 24),
        CGPoint(x: 28, y: 28),
        CGPoint(x: 24, y: 45),
        CGPoint(x: 20, y: 28),
        CGPoint(x: 3, y: 24),
        CGPoint(x: 20, y: 20),
    ])
    fillPath(ctx, flare, fill: color("#ffffff", alpha: 0.95))
    return bitmap
}

func write(_ bitmap: NSBitmapImageRep, to url: URL) throws {
    guard let data = bitmap.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "OrbitalHUDGenerator", code: 3)
    }
    try data.write(to: url)
    print("wrote \(url.path) (\(bitmap.pixelsWide)x\(bitmap.pixelsHigh))")
}

try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
try write(try renderChrome(opaque: false), to: assetsDir.appendingPathComponent("chrome@2x.png"))
try write(try renderChrome(opaque: true), to: assetsDir.appendingPathComponent("chrome-opaque@2x.png"))
try write(try renderOrbitalRadarSpriteSheet(), to: assetsDir.appendingPathComponent("orbital-radar.png"))
try write(try renderPlasmaSparkSprite(), to: assetsDir.appendingPathComponent("plasma-spark.png"))
