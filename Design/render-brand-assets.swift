#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Renders SwiftPili's standalone Light & Dark 512x512 App Icon PNGs (transparent outside squircle)
// for README <picture> adaptive header and altsource.json iconURL.

let repoRoot = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let outDir = repoRoot.appendingPathComponent("docs/images", isDirectory: true)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func srgb(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
}

func roundedTrianglePath(vertices: [CGPoint], cornerRadius: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let n = vertices.count
    var segments: [(CGPoint, CGPoint, CGPoint, CGPoint)] = []
    for i in 0 ..< n {
        let prev = vertices[(i - 1 + n) % n]
        let curr = vertices[i]
        let next = vertices[(i + 1) % n]
        let v1 = CGPoint(x: prev.x - curr.x, y: prev.y - curr.y)
        let v2 = CGPoint(x: next.x - curr.x, y: next.y - curr.y)
        let l1 = hypot(v1.x, v1.y)
        let l2 = hypot(v2.x, v2.y)
        let u1 = CGPoint(x: v1.x / l1, y: v1.y / l1)
        let u2 = CGPoint(x: v2.x / l2, y: v2.y / l2)
        let dot = max(-1.0, min(1.0, u1.x * u2.x + u1.y * u2.y))
        let alpha = acos(dot)
        let tanDist = cornerRadius / tan(alpha / 2.0)
        let t1 = CGPoint(x: curr.x + u1.x * tanDist, y: curr.y + u1.y * tanDist)
        let t2 = CGPoint(x: curr.x + u2.x * tanDist, y: curr.y + u2.y * tanDist)
        let sweep = .pi - alpha
        let k = (4.0 / 3.0) * tan(sweep / 4.0) * cornerRadius
        let c1 = CGPoint(x: t1.x - u1.x * k, y: t1.y - u1.y * k)
        let c2 = CGPoint(x: t2.x - u2.x * k, y: t2.y - u2.y * k)
        segments.append((t1, c1, c2, t2))
    }
    path.move(to: segments[0].0)
    for (idx, seg) in segments.enumerated() {
        if idx > 0 { path.addLine(to: seg.0) }
        path.addCurve(to: seg.3, control1: seg.1, control2: seg.2)
    }
    path.closeSubpath()
    return path
}

func renderIcon(side: Int, isDark: Bool, paddedShadow: Bool, to url: URL) throws {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: side,
        pixelsHigh: side,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: side * 4,
        bitsPerPixel: 32
    )!
    let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = nsCtx
    let cg = nsCtx.cgContext
    cg.translateBy(x: 0, y: CGFloat(side))
    cg.scaleBy(x: 1, y: -1)

    let canvas = CGRect(x: 0, y: 0, width: CGFloat(side), height: CGFloat(side))
    cg.clear(canvas)

    let inset: CGFloat = paddedShadow ? CGFloat(side) * 0.06 : 0
    let rect = canvas.insetBy(dx: inset, dy: inset)
    let radius = rect.width * 0.225
    let squircle = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    if paddedShadow {
        cg.saveGState()
        cg.setShadow(
            offset: CGSize(width: 0, height: -CGFloat(side) * 0.02),
            blur: CGFloat(side) * 0.045,
            color: srgb(0x000000, alpha: isDark ? 0.36 : 0.13).cgColor
        )
        cg.addPath(squircle)
        cg.setFillColor(srgb(isDark ? 0x16171C : 0xFFFFFF).cgColor)
        cg.fillPath()
        cg.restoreGState()
    }

    cg.saveGState()
    cg.addPath(squircle)
    cg.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bgColors: [CGColor] = isDark
        ? [srgb(0x25262B).cgColor, srgb(0x101115).cgColor]
        : [srgb(0xFFFFFF).cgColor, srgb(0xF2F3F7).cgColor]
    let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors as CFArray, locations: [0.0, 1.0])!
    cg.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: rect.minX, y: rect.minY),
        end: CGPoint(x: rect.minX, y: rect.maxY),
        options: []
    )

    let center = CGPoint(x: rect.midX, y: rect.midY)
    let discRadius = rect.width * (372.0 / 1024.0)
    let discRect = CGRect(
        x: center.x - discRadius,
        y: center.y - discRadius,
        width: discRadius * 2,
        height: discRadius * 2
    )
    cg.setFillColor(srgb(0xFB7299, alpha: isDark ? 0.20 : 0.15).cgColor)
    cg.fillEllipse(in: discRect)

    let scale = rect.width / 1024.0
    let cx = rect.minX + 494.0 * scale
    let cy = rect.minY + 512.0 * scale
    let rv = 286.0 * scale
    let vRight = CGPoint(x: cx + rv * 0.98, y: cy)
    let vTop = CGPoint(x: cx - rv * 0.52, y: cy - rv * 0.87)
    let vBot = CGPoint(x: cx - rv * 0.52, y: cy + rv * 0.87)
    let playPath = roundedTrianglePath(vertices: [vTop, vRight, vBot], cornerRadius: 48.0 * scale)

    cg.saveGState()
    cg.setShadow(
        offset: CGSize(width: 0, height: -rect.width * 0.014),
        blur: rect.width * 0.036,
        color: srgb(0xFB7299, alpha: isDark ? 0.34 : 0.22).cgColor
    )
    cg.addPath(playPath)
    cg.setFillColor(srgb(isDark ? 0xFF7AA3 : 0xFA628F).cgColor)
    cg.fillPath()
    cg.restoreGState()
    cg.restoreGState()

    // Subtle crisp edge rim so light icon pops cleanly on white GitHub background
    cg.addPath(squircle)
    cg.setStrokeColor(isDark ? srgb(0xFFFFFF, alpha: 0.14).cgColor : srgb(0x000000, alpha: 0.08).cgColor)
    cg.setLineWidth(max(1.5, rect.width * 0.0035))
    cg.strokePath()

    let data = rep.representation(using: .png, properties: [:])!
    try data.write(to: url, options: .atomic)
    print("Wrote \(url.path) (\(data.count / 1024) KB)")
}

// Edge-to-edge 512x512 icon for altsource.json
try renderIcon(side: 512, isDark: true, paddedShadow: false, to: outDir.appendingPathComponent("app-icon.png"))
// Light & Dark README header icons with subtle natural drop shadow
try renderIcon(side: 512, isDark: false, paddedShadow: true, to: outDir.appendingPathComponent("app-icon-light.png"))
try renderIcon(side: 512, isDark: true, paddedShadow: true, to: outDir.appendingPathComponent("app-icon-dark.png"))
