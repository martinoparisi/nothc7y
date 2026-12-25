// Renders the nothc7y app icon at every macOS size.
// Usage: swift Tools/make-icon.swift Resources/Assets.xcassets/AppIcon.appiconset
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a).cgColor }

func render(size: Int) -> Data {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    // Apple icon grid: 824/1024 body, centred, continuous corners.
    let inset = s * 100 / 1024
    let body = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let radius = body.width * 0.225
    let path = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: rgb(0, 0, 0, 0.35))
    ctx.addPath(path); ctx.setFillColor(rgb(0, 0, 0)); ctx.fillPath()
    ctx.restoreGState()

    // "Screen": deep blue-graphite gradient.
    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                              colors: [rgb(0.17, 0.19, 0.27), rgb(0.06, 0.07, 0.10)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])

    // The notch with live-activity wings, hanging from the top edge.
    let nw = body.width * 0.70, nh = body.height * 0.17, ear = body.width * 0.035, br = nh * 0.55
    let nx = body.midX - nw / 2, top = body.maxY
    let notch = CGMutablePath()
    notch.move(to: CGPoint(x: nx - ear, y: top))
    notch.addQuadCurve(to: CGPoint(x: nx, y: top - ear), control: CGPoint(x: nx, y: top))
    notch.addLine(to: CGPoint(x: nx, y: top - nh + br))
    notch.addQuadCurve(to: CGPoint(x: nx + br, y: top - nh), control: CGPoint(x: nx, y: top - nh))
    notch.addLine(to: CGPoint(x: nx + nw - br, y: top - nh))
    notch.addQuadCurve(to: CGPoint(x: nx + nw, y: top - nh + br), control: CGPoint(x: nx + nw, y: top - nh))
    notch.addLine(to: CGPoint(x: nx + nw, y: top - ear))
    notch.addQuadCurve(to: CGPoint(x: nx + nw + ear, y: top), control: CGPoint(x: nx + nw, y: top))
    notch.closeSubpath()
    ctx.addPath(notch); ctx.setFillColor(rgb(0, 0, 0)); ctx.fillPath()

    // Left wing: cover art. Right wing: waveform.
    let art = CGRect(x: nx + nh * 0.28, y: top - nh * 0.82, width: nh * 0.6, height: nh * 0.6)
    ctx.addPath(CGPath(roundedRect: art, cornerWidth: art.width * 0.25, cornerHeight: art.width * 0.25, transform: nil))
    ctx.setFillColor(rgb(1, 0.62, 0.04)); ctx.fillPath()
    let barW = nh * 0.11
    for (i, h) in [0.35, 0.65, 0.45, 0.6].enumerated() {
        let bh = nh * 0.62 * h
        let x = nx + nw - nh * 0.85 + CGFloat(i) * barW * 1.9
        let bar = CGRect(x: x, y: top - nh * 0.52 - bh / 2, width: barW, height: bh)
        ctx.addPath(CGPath(roundedRect: bar, cornerWidth: barW / 2, cornerHeight: barW / 2, transform: nil))
    }
    ctx.setFillColor(rgb(0.19, 0.82, 0.35)); ctx.fillPath()

    // Three usage gauges: Claude, AGY, ChatGPT.
    let gx = body.minX + body.width * 0.18, gw = body.width * 0.64, gh = body.height * 0.055
    for (i, (fill, color)) in [(0.38, rgb(0.85, 0.47, 0.34)), (0.72, rgb(0.34, 0.55, 0.98)), (0.55, rgb(0.06, 0.64, 0.5))].enumerated() {
        let y = body.minY + body.height * (0.44 - CGFloat(i) * 0.12)
        let track = CGRect(x: gx, y: y, width: gw, height: gh)
        ctx.addPath(CGPath(roundedRect: track, cornerWidth: gh / 2, cornerHeight: gh / 2, transform: nil))
        ctx.setFillColor(rgb(1, 1, 1, 0.12)); ctx.fillPath()
        let full = CGRect(x: gx, y: y, width: gw * fill, height: gh)
        ctx.addPath(CGPath(roundedRect: full, cornerWidth: gh / 2, cornerHeight: gh / 2, transform: nil))
        ctx.setFillColor(color); ctx.fillPath()
    }

    // Top highlight
    let hg = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [rgb(1, 1, 1, 0.08), rgb(1, 1, 1, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(hg, start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.midY), options: [])
    ctx.restoreGState()

    ctx.addPath(CGPath(roundedRect: body.insetBy(dx: s * 0.004, dy: s * 0.004), cornerWidth: radius, cornerHeight: radius, transform: nil))
    ctx.setStrokeColor(rgb(1, 1, 1, 0.12)); ctx.setLineWidth(max(1, s * 0.006)); ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = points * scale
        let name = "icon_\(px).png"
        if !FileManager.default.fileExists(atPath: output.appendingPathComponent(name).path) {
            try! render(size: px).write(to: output.appendingPathComponent(name))
        }
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try! JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys]).write(to: output.appendingPathComponent("Contents.json"))
print("wrote icons to \(output.path)")
