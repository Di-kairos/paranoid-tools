// App icon in the ark-hub ecosystem style (Offline Kit's porcelain tile, ink object, gold accent) with the
// Paranoid Tools mark from assets/logo.svg: a key whose bow is the terminal square with a ">" prompt.
// Run: swift tools/render_icon.swift ParanoidTools/Assets.xcassets/AppIcon.appiconset
// Geometry in 1024 units (macOS template: 824 tile offset by 100), y down.
import AppKit

func c(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
            components: [CGFloat(hex >> 16 & 255) / 255, CGFloat(hex >> 8 & 255) / 255, CGFloat(hex & 255) / 255, a])!
}
func grad(_ cols: [CGColor], _ locs: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: cols as CFArray, locations: locs)!
}
func fill(_ ctx: CGContext, _ path: CGPath, _ g: CGGradient, _ from: CGPoint, _ to: CGPoint) {
    ctx.saveGState(); ctx.addPath(path); ctx.clip(); ctx.drawLinearGradient(g, start: from, end: to, options: []); ctx.restoreGState()
}

func render(_ px: Int) -> Data {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(px) / 1024
    ctx.translateBy(x: 0, y: CGFloat(px)); ctx.scaleBy(x: s, y: -s)   // y down, 1024 units

    // Porcelain tile with the macOS template shadow — the same as Offline Kit
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 20 * s, color: c(0x000000, 0.3))
    ctx.addPath(tile); ctx.setFillColor(c(0xFAF8F5)); ctx.fillPath()
    ctx.restoreGState()
    fill(ctx, tile, grad([c(0xFFFFFF), c(0xF1EDE6)], [0, 1]), CGPoint(x: 0, y: 100), CGPoint(x: 0, y: 924))
    ctx.addPath(tile); ctx.setStrokeColor(c(0x000000, 0.06)); ctx.setLineWidth(2); ctx.strokePath()

    // At 16/32 px the whole key turns to noise: only the bow with its prompt, scaled up to fill the tile
    let small = px <= 32
    if small {
        ctx.translateBy(x: 512, y: 512); ctx.scaleBy(x: 1.55, y: 1.55); ctx.translateBy(x: -662, y: -512)
    } else {
        ctx.translateBy(x: 18, y: 0)   // the key spans 196…792: centered on the tile
    }

    // The key in ink: shaft with a pointed tip, two teeth, and the square bow
    let key = CGMutablePath()
    if !small {
        key.move(to: CGPoint(x: 196, y: 512))
        key.addLine(to: CGPoint(x: 240, y: 474))
        key.addLine(to: CGPoint(x: 560, y: 474))
        key.addLine(to: CGPoint(x: 560, y: 550))
        key.addLine(to: CGPoint(x: 422, y: 550))
        key.addLine(to: CGPoint(x: 422, y: 600))
        key.addLine(to: CGPoint(x: 370, y: 600))
        key.addLine(to: CGPoint(x: 370, y: 550))
        key.addLine(to: CGPoint(x: 340, y: 550))
        key.addLine(to: CGPoint(x: 340, y: 628))
        key.addLine(to: CGPoint(x: 284, y: 628))
        key.addLine(to: CGPoint(x: 284, y: 550))
        key.addLine(to: CGPoint(x: 240, y: 550))
        key.closeSubpath()
    }
    key.addPath(CGPath(roundedRect: CGRect(x: 532, y: 382, width: 260, height: 260), cornerWidth: 40, cornerHeight: 40, transform: nil))
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -16 * s), blur: 20 * s, color: c(0x000000, 0.26))
    ctx.addPath(key); ctx.setFillColor(c(0x100D10)); ctx.fillPath()
    ctx.restoreGState()
    fill(ctx, key, grad([c(0x332B31), c(0x100D10)], [0, 1]), CGPoint(x: 0, y: 382), CGPoint(x: 0, y: 642))

    // Gold thread along the shaft — from 64 px on, as on the ark's hull
    if px >= 64 {
        ctx.setStrokeColor(c(0x8A6C2E, 0.9)); ctx.setLineWidth(7)
        ctx.move(to: CGPoint(x: 262, y: 512)); ctx.addLine(to: CGPoint(x: 532, y: 512)); ctx.strokePath()
    }

    // The ">" prompt in gold, engraved into the bow
    let prompt = CGMutablePath()
    prompt.move(to: CGPoint(x: 616, y: 446))
    prompt.addLine(to: CGPoint(x: 704, y: 512))
    prompt.addLine(to: CGPoint(x: 616, y: 578))
    let stroke = prompt.copy(strokingWithWidth: small ? 46 : 36, lineCap: .round, lineJoin: .round, miterLimit: 10)
    fill(ctx, stroke, grad([c(0xE9D4A0), c(0xC9A76A), c(0x8A6C2E)], [0, 0.55, 1]), CGPoint(x: 0, y: 446), CGPoint(x: 0, y: 578))
    return png(ctx)
}

func png(_ ctx: CGContext) -> Data {
    NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

guard CommandLine.arguments.count == 2 else {
    print("usage: swift tools/render_icon.swift ParanoidTools/Assets.xcassets/AppIcon.appiconset"); exit(1)
}

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
var images: [String] = []
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
        try render(pt * scale).write(to: dir.appendingPathComponent(name))
        images.append(#"    { "filename" : "\#(name)", "idiom" : "mac", "scale" : "\#(scale)x", "size" : "\#(pt)x\#(pt)" }"#)
    }
}
let json = "{\n  \"images\" : [\n" + images.joined(separator: ",\n") + "\n  ],\n  \"info\" : { \"author\" : \"xcode\", \"version\" : 1 }\n}\n"
try json.write(to: dir.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
print("rendered \(images.count) images")
