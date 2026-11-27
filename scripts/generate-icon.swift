#!/usr/bin/env swift
import AppKit
import CoreGraphics

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate-icon.swift <output-iconset-dir>\n", stderr)
    exit(1)
}

let outputDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

func renderIcon(pixelSize: Int) -> NSImage {
    let size = CGFloat(pixelSize)
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    defer { image.unlockFocus() }

    guard let ctx = NSGraphicsContext.current?.cgContext else { return image }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let inset = size * 0.08
    let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let radius = rect.width * 0.225

    // Background squircle with rich macOS sapphire-indigo gradient
    let bgPath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let colors = [
        CGColor(red: 0.14, green: 0.52, blue: 1.00, alpha: 1.0),
        CGColor(red: 0.12, green: 0.30, blue: 0.88, alpha: 1.0),
        CGColor(red: 0.09, green: 0.14, blue: 0.42, alpha: 1.0)
    ] as CFArray
    let locations: [CGFloat] = [0.0, 0.55, 1.0]
    if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: rect.minX, y: rect.maxY),
            end: CGPoint(x: rect.maxX, y: rect.minY),
            options: []
        )
    }

    // Soft top radial glow
    let glowColors = [
        CGColor(red: 0.55, green: 0.85, blue: 1.0, alpha: 0.38),
        CGColor(red: 0.55, green: 0.85, blue: 1.0, alpha: 0.0)
    ] as CFArray
    if let radial = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0, 1]) {
        ctx.drawRadialGradient(
            radial,
            startCenter: CGPoint(x: rect.midX - rect.width * 0.14, y: rect.maxY - rect.height * 0.16),
            startRadius: 0,
            endCenter: CGPoint(x: rect.midX - rect.width * 0.14, y: rect.maxY - rect.height * 0.16),
            endRadius: rect.width * 0.62,
            options: []
        )
    }
    ctx.restoreGState()

    // Subtle crisp inner highlight ring
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.22))
    ctx.setLineWidth(max(1, size * 0.014))
    ctx.strokePath()
    ctx.restoreGState()

    // Magnifying glass ring
    let lensCenter = CGPoint(x: rect.midX - rect.width * 0.055, y: rect.midY + rect.height * 0.065)
    let lensRadius = rect.width * 0.245
    let strokeWidth = max(2, rect.width * 0.088)

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -size * 0.02),
        blur: size * 0.04,
        color: CGColor(red: 0.03, green: 0.06, blue: 0.18, alpha: 0.45)
    )

    // Handle
    let handleStart = CGPoint(
        x: lensCenter.x + lensRadius * 0.72,
        y: lensCenter.y - lensRadius * 0.72
    )
    let handleEnd = CGPoint(
        x: rect.midX + rect.width * 0.295,
        y: rect.midY - rect.height * 0.295
    )
    ctx.setLineCap(.round)
    ctx.setLineWidth(strokeWidth * 1.08)
    ctx.setStrokeColor(CGColor(red: 0.96, green: 0.98, blue: 1.0, alpha: 1.0))
    ctx.move(to: handleStart)
    ctx.addLine(to: handleEnd)
    ctx.strokePath()

    // Lens circle
    ctx.setLineWidth(strokeWidth)
    ctx.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.98))
    ctx.addArc(center: lensCenter, radius: lensRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()
    ctx.restoreGState()

    // Golden-cyan lightning bolt inside lens (symbolizing instant speed)
    ctx.saveGState()
    let bolt = CGMutablePath()
    let bx = lensCenter.x
    let by = lensCenter.y
    let s = lensRadius * 0.62
    bolt.move(to: CGPoint(x: bx + s * 0.15, y: by + s * 0.85))
    bolt.addLine(to: CGPoint(x: bx - s * 0.48, y: by - s * 0.05))
    bolt.addLine(to: CGPoint(x: bx - s * 0.02, y: by - s * 0.05))
    bolt.addLine(to: CGPoint(x: bx - s * 0.20, y: by - s * 0.85))
    bolt.addLine(to: CGPoint(x: bx + s * 0.50, y: by + s * 0.10))
    bolt.addLine(to: CGPoint(x: bx + s * 0.02, y: by + s * 0.10))
    bolt.closeSubpath()

    ctx.addPath(bolt)
    ctx.setFillColor(CGColor(red: 1.0, green: 0.86, blue: 0.28, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    return image
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in specs {
    let img = renderIcon(pixelSize: px)
    guard let tiff = img.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else {
        fputs("Failed to encode \(filename)\n", stderr)
        exit(1)
    }
    try png.write(to: outputDir.appendingPathComponent(filename))
}
