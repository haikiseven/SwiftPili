#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Applies clean native iPhone screen corner rounding (transparent corners, zero fake bezel,
// zero overlays) at crisp 2x Retina resolution (804x1748) for fast GitHub README loading.

let mapping: [(src: String, dst: String)] = [
    ("/tmp/real_shots/1_home_guest.png", "docs/images/screen-home.png"),
    ("/tmp/real_shots/2_player_pink.png", "docs/images/screen-player.png"),
    ("/tmp/real_shots/3_bangumi_pink.png", "docs/images/screen-bangumi.png"),
    ("/tmp/real_shots/4_downloads_clean2.png", "docs/images/screen-downloads.png"),
]

let targetW = 804
let targetH = 1748
let cornerRadius: CGFloat = 96.0 // Matches iPhone 17 Pro continuous screen corner curvature at 804px width

for item in mapping {
    let srcURL = URL(fileURLWithPath: item.src)
    let dstURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(item.dst)
    guard let nsImg = NSImage(contentsOf: srcURL),
          let cgImg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil)
    else {
        fatalError("Missing source image: \(item.src)")
    }

    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: targetW,
        pixelsHigh: targetH,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: targetW * 4,
        bitsPerPixel: 32
    )!
    let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = nsCtx
    let cg = nsCtx.cgContext

    let rect = CGRect(x: 0, y: 0, width: CGFloat(targetW), height: CGFloat(targetH))
    cg.clear(rect)
    let clipPath = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    cg.addPath(clipPath)
    cg.clip()
    cg.interpolationQuality = .high
    cg.draw(cgImg, in: rect)

    let png = rep.representation(using: .png, properties: [:])!
    try png.write(to: dstURL, options: .atomic)
    print("Wrote \(dstURL.path) (\(png.count / 1024) KB)")
}
