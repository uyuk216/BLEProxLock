// Generates the BLEProxLock app icon programmatically.
// Usage: swift scripts/make-icon.swift <outdir>
// Produces <outdir>/AppIcon.iconset and <outdir>/AppIcon.icns (via iconutil).
// Design: flat macOS squircle in one teal color, white lock with two radio-wave arcs per side.
import AppKit

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write(Data("usage: swift scripts/make-icon.swift <outdir>\n".utf8))
    exit(2)
}
let outDir = URL(fileURLWithPath: args[1], isDirectory: true)
let iconset = outDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func render(pixels: Int) -> Data {
    let s = CGFloat(pixels)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.clear(CGRect(x: 0, y: 0, width: s, height: s))

    // macOS icon grid: 824/1024 body centered, corner radius ~185/1024.
    let inset = s * 100 / 1024
    let body = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let radius = s * 185 / 1024
    let squircle = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // One flat color, no gradient, no shadow (macOS draws its own).
    let base = NSColor(srgbRed: 0.16, green: 0.36, blue: 0.33, alpha: 1)   // #295C54, deep teal
    ctx.addPath(squircle)
    ctx.setFillColor(base.cgColor)
    ctx.fillPath()

    // White glyph: lock body + shackle, with radio waves on both sides.
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.setStrokeColor(NSColor.white.cgColor)
    ctx.setLineCap(.round)
    let u = s / 1024
    let cx = s / 2
    let lockW = 300 * u, lockH = 230 * u
    let lockRect = CGRect(x: cx - lockW / 2, y: 300 * u, width: lockW, height: lockH)
    ctx.addPath(CGPath(roundedRect: lockRect, cornerWidth: 44 * u, cornerHeight: 44 * u, transform: nil))
    ctx.fillPath()
    // Shackle.
    ctx.setLineWidth(52 * u)
    let shR = 100 * u
    let shBase = lockRect.maxY
    ctx.move(to: CGPoint(x: cx - shR, y: shBase))
    ctx.addLine(to: CGPoint(x: cx - shR, y: shBase + 70 * u))
    ctx.addArc(center: CGPoint(x: cx, y: shBase + 70 * u), radius: shR, startAngle: .pi, endAngle: 0, clockwise: true)
    ctx.addLine(to: CGPoint(x: cx + shR, y: shBase))
    ctx.strokePath()
    // Keyhole (cut out in the base color).
    ctx.setFillColor(base.cgColor)
    let kh = CGPoint(x: cx, y: lockRect.midY + 14 * u)
    ctx.fillEllipse(in: CGRect(x: kh.x - 30 * u, y: kh.y - 30 * u, width: 60 * u, height: 60 * u))
    ctx.fill(CGRect(x: kh.x - 13 * u, y: kh.y - 80 * u, width: 26 * u, height: 70 * u))
    // Radio waves.
    let waveCenter = CGPoint(x: cx, y: lockRect.midY + 20 * u)
    for (i, r) in [CGFloat(230), 320].enumerated() {
        ctx.setLineWidth((i == 0 ? 40 : 34) * u)
        ctx.setStrokeColor(NSColor.white.cgColor)
        for side in [0.0, CGFloat.pi] {
            ctx.addArc(center: waveCenter, radius: r * u, startAngle: side - 0.5, endAngle: side + 0.5, clockwise: false)
            ctx.strokePath()
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try render(pixels: base * scale).write(to: iconset.appendingPathComponent(name))
    }
}
let icns = outDir.appendingPathComponent("AppIcon.icns")
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", icns.path]
try p.run()
p.waitUntilExit()
guard p.terminationStatus == 0 else { exit(p.terminationStatus) }
print("Wrote \(icns.path)")
