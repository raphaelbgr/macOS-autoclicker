// compose.swift - composites one App Store screenshot from a JSON spec.
//
//   swiftc -O compose.swift -o compose && ./compose spec.json [out.png]
//
// Spec (all coordinates are CANVAS pixels, origin top-left, unless noted):
// {
//   "output": "01-running.png",            // file name, written next to the spec unless [out.png] is given
//   "size": [2880, 1800],
//   "background": { "image": "bg.png" | null,            // scaled to fill, centred; optional
//                   "blur": 8, "darken": 0.45,           // optional: gaussian sigma (px at 2880 wide), black wash 0...1
//                   "gradient": ["#0B1030", "#3A1C71"],  // fallback / underlay, top-left -> bottom-right
//                   "overlay": "#00000040" },            // optional #RRGGBB or #RRGGBBAA wash over the image
//   "headline":    { "text": "...", "size": 120, "color": "#FFFFFF", "y": 120, "weight": "bold",
//                    "align": "center" | "left", "x": 160 },        // x only for left align
//   "subheadline": { "text": "...", "size": 54, "color": "#E8E8FF", "y": 280, "weight": "medium" },
//   "windows": [ { "image": "win.png", "x": 360, "y": 420, "width": 2160,   // height follows aspect ratio
//                  "hidden": false,                     // true = not drawn, only usable as a callout source
//                  "cornerRadius": 26, "shadow": true } ],
//   "callouts": [ { "window": 0,                         // index into "windows"
//                   "sourceRect": [x, y, w, h],          // in the window IMAGE's own pixels
//                   "zoom": 2.0,                         // inset = sourceRect size * zoom * (window dest width / image width)
//                   "dest": [x, y],                      // inset top-left on the canvas
//                   "cornerRadius": 28, "borderColor": "#FFFFFF", "borderWidth": 6,
//                   "connector": true,                   // line from the source rect to the inset
//                   "highlight": true,                   // outline the source rect on the window
//                   "label": "optional caption pill drawn just below the inset, left-aligned" } ]
// }
// The PNG is written without an alpha channel.

import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

func fail(_ m: String) -> Never { FileHandle.standardError.write(Data("COMPOSE_FAIL \(m)\n".utf8)); exit(1) }

func color(_ s: String?, _ def: String = "#FFFFFF") -> NSColor {
    var h = (s ?? def).trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    if h.count == 6 { h += "FF" }
    guard h.count == 8, let v = UInt64(h, radix: 16) else { fail("bad color \(s ?? "")") }
    return NSColor(srgbRed: CGFloat((v >> 24) & 255) / 255, green: CGFloat((v >> 16) & 255) / 255,
                   blue: CGFloat((v >> 8) & 255) / 255, alpha: CGFloat(v & 255) / 255)
}

let args = CommandLine.arguments
guard args.count >= 2 else { fail("usage: compose spec.json [out.png]") }
let specURL = URL(fileURLWithPath: args[1])
guard let data = try? Data(contentsOf: specURL),
      let spec = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { fail("cannot read spec") }
let baseDir = specURL.deletingLastPathComponent()
func path(_ p: String) -> URL { p.hasPrefix("/") ? URL(fileURLWithPath: p) : baseDir.appendingPathComponent(p) }
func loadImage(_ p: String) -> CGImage {
    guard let src = CGImageSourceCreateWithURL(path(p) as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { fail("cannot load image \(p)") }
    return img
}

let size = (spec["size"] as? [Double]) ?? [2880, 1800]
let W = Int(size[0]), H = Int(size[1])
let outName = (spec["output"] as? String) ?? "shot.png"
let outURL = args.count >= 3 ? URL(fileURLWithPath: args[2]) : baseDir.appendingPathComponent(outName)

guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { fail("context") }
ctx.interpolationQuality = .high
// Flip to a top-left origin.
ctx.translateBy(x: 0, y: CGFloat(H)); ctx.scaleBy(x: 1, y: -1)
let gc = NSGraphicsContext(cgContext: ctx, flipped: true)
NSGraphicsContext.current = gc

// MARK: Background
let bg = spec["background"] as? [String: Any] ?? [:]
let grad = (bg["gradient"] as? [String]) ?? ["#0B1030", "#3A1C71"]
NSGradient(starting: color(grad[0]), ending: color(grad.count > 1 ? grad[1] : grad[0]))!
    .draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: -45)
if let ip = bg["image"] as? String, !ip.isEmpty {
    var img = loadImage(ip)
    if let blur = bg["blur"] as? Double, blur > 0 {   // gaussian sigma in canvas px at 2880 wide, applied before the cover scale
        let ci = CIImage(cgImage: img).clampedToExtent().applyingGaussianBlur(sigma: blur * Double(img.width) / Double(W))
        if let b = CIContext().createCGImage(ci, from: CIImage(cgImage: img).extent) { img = b }
    }
    let s = max(CGFloat(W) / CGFloat(img.width), CGFloat(H) / CGFloat(img.height))
    let w = CGFloat(img.width) * s, h = CGFloat(img.height) * s
    ctx.saveGState()
    ctx.translateBy(x: (CGFloat(W) - w) / 2, y: (CGFloat(H) + h) / 2); ctx.scaleBy(x: 1, y: -1)
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    ctx.restoreGState()
}
if let dk = bg["darken"] as? Double, dk > 0 { NSColor.black.withAlphaComponent(CGFloat(dk)).setFill(); NSRect(x: 0, y: 0, width: W, height: H).fill() }
if let ov = bg["overlay"] as? String { color(ov).setFill(); NSRect(x: 0, y: 0, width: W, height: H).fill() }

// MARK: Text
func weight(_ s: String?) -> NSFont.Weight {
    switch s { case "heavy": return .heavy; case "black": return .black; case "semibold": return .semibold
    case "medium": return .medium; case "regular": return .regular; default: return .bold }
}
func drawText(_ t: [String: Any]?) {
    guard let t, let text = t["text"] as? String else { return }
    let size = CGFloat((t["size"] as? Double) ?? 100)
    let font = NSFont.systemFont(ofSize: size, weight: weight(t["weight"] as? String))
    let para = NSMutableParagraphStyle(); para.lineBreakMode = .byWordWrapping
    let left = (t["align"] as? String) == "left"
    para.alignment = left ? .left : .center
    let shadow = NSShadow(); shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = size * 0.12; shadow.shadowOffset = NSSize(width: 0, height: size * 0.04)
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color(t["color"] as? String),
                                               .paragraphStyle: para, .shadow: shadow]
    let y = CGFloat((t["y"] as? Double) ?? 100)
    let margin = CGFloat((t["x"] as? Double) ?? 160)
    let rect = left ? NSRect(x: margin, y: y, width: CGFloat(W) - 2 * margin, height: size * 3)
                    : NSRect(x: 120, y: y, width: CGFloat(W) - 240, height: size * 3)
    (text as NSString).draw(in: rect, withAttributes: attrs)
}
drawText(spec["headline"] as? [String: Any])
drawText(spec["subheadline"] as? [String: Any])

// MARK: Windows
struct Placed { var image: CGImage; var rect: CGRect }
var placed: [Placed] = []
for w in (spec["windows"] as? [[String: Any]]) ?? [] {
    guard let ip = w["image"] as? String else { fail("window without image") }
    let img = loadImage(ip)
    let dw = CGFloat((w["width"] as? Double) ?? Double(img.width))
    let dh = dw * CGFloat(img.height) / CGFloat(img.width)
    let rect = CGRect(x: CGFloat((w["x"] as? Double) ?? 0), y: CGFloat((w["y"] as? Double) ?? 0), width: dw, height: dh)
    let radius = CGFloat((w["cornerRadius"] as? Double) ?? 26)
    if (w["hidden"] as? Bool) ?? false { placed.append(Placed(image: img, rect: rect)); continue }   // callout source only
    if (w["shadow"] as? Bool) ?? true {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -dw * 0.02), blur: dw * 0.045,
                      color: NSColor.black.withAlphaComponent(0.55).cgColor)
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)); ctx.fillPath()
        ctx.restoreGState()
    }
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)); ctx.clip()
    ctx.translateBy(x: rect.minX, y: rect.maxY); ctx.scaleBy(x: 1, y: -1)
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: dw, height: dh))
    ctx.restoreGState()
    placed.append(Placed(image: img, rect: rect))
}

// MARK: Callouts
for c in (spec["callouts"] as? [[String: Any]]) ?? [] {
    let wi = (c["window"] as? Int) ?? 0
    guard wi < placed.count, let sr = c["sourceRect"] as? [Double], sr.count == 4,
          let dest = c["dest"] as? [Double], dest.count == 2 else { fail("bad callout") }
    let p = placed[wi]
    let k = p.rect.width / CGFloat(p.image.width)           // image px -> canvas px
    let zoom = CGFloat((c["zoom"] as? Double) ?? 2)
    let src = CGRect(x: sr[0], y: sr[1], width: sr[2], height: sr[3])
    let srcOnCanvas = CGRect(x: p.rect.minX + src.minX * k, y: p.rect.minY + src.minY * k,
                             width: src.width * k, height: src.height * k)
    let inset = CGRect(x: dest[0], y: dest[1], width: src.width * k * zoom, height: src.height * k * zoom)
    let radius = CGFloat((c["cornerRadius"] as? Double) ?? 28)
    let bw = CGFloat((c["borderWidth"] as? Double) ?? 6)
    let bcol = color(c["borderColor"] as? String)

    if (c["highlight"] as? Bool) ?? true {
        bcol.setStroke()
        let hp = NSBezierPath(roundedRect: srcOnCanvas.insetBy(dx: -4, dy: -4), xRadius: 10, yRadius: 10)
        hp.lineWidth = max(3, bw * 0.6); hp.stroke()
    }
    if (c["connector"] as? Bool) ?? true {
        ctx.saveGState()
        bcol.withAlphaComponent(0.9).setStroke()
        let line = NSBezierPath(); line.lineWidth = max(3, bw * 0.6); line.lineCapStyle = .round
        line.setLineDash([14, 12], count: 2, phase: 0)
        let a = NSPoint(x: srcOnCanvas.midX, y: srcOnCanvas.midY), b = NSPoint(x: inset.midX, y: inset.midY)
        // Start/end on the rect borders, not the centres.
        func edge(_ r: CGRect, toward t: NSPoint) -> NSPoint {
            let cx = r.midX, cy = r.midY, dx = t.x - cx, dy = t.y - cy
            if dx == 0 && dy == 0 { return NSPoint(x: cx, y: cy) }
            let sx = dx == 0 ? CGFloat.infinity : (r.width / 2) / abs(dx)
            let sy = dy == 0 ? CGFloat.infinity : (r.height / 2) / abs(dy)
            let s = min(sx, sy); return NSPoint(x: cx + dx * s, y: cy + dy * s)
        }
        line.move(to: edge(srcOnCanvas.insetBy(dx: -4, dy: -4), toward: b)); line.line(to: edge(inset, toward: a)); line.stroke()
        ctx.restoreGState()
    }
    // Inset: shadow, clipped zoomed crop, border.
    let rp = CGPath(roundedRect: inset, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 40, color: NSColor.black.withAlphaComponent(0.6).cgColor)
    ctx.setFillColor(NSColor.black.cgColor); ctx.addPath(rp); ctx.fillPath()
    ctx.restoreGState()
    if let crop = p.image.cropping(to: src.integral) {
        ctx.saveGState()
        ctx.addPath(rp); ctx.clip()
        ctx.translateBy(x: inset.minX, y: inset.maxY); ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: inset.width, height: inset.height))
        ctx.restoreGState()
    }
    bcol.setStroke()
    let bp = NSBezierPath(roundedRect: inset, xRadius: radius, yRadius: radius); bp.lineWidth = bw; bp.stroke()
    if let label = c["label"] as? String {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 44, weight: .semibold),
                                                   .foregroundColor: NSColor.white]
        let sz = (label as NSString).size(withAttributes: attrs)
        let pill = CGRect(x: inset.minX, y: inset.maxY + 16, width: sz.width + 48, height: sz.height + 20)
        color("#000000A0").setFill(); NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        (label as NSString).draw(at: NSPoint(x: pill.minX + 24, y: pill.minY + 10), withAttributes: attrs)
    }
}

// MARK: Write
guard let out = ctx.makeImage(),
      let dst = CGImageDestinationCreateWithURL(outURL as CFURL, UTType.png.identifier as CFString, 1, nil) else { fail("encode") }
CGImageDestinationAddImage(dst, out, nil)
guard CGImageDestinationFinalize(dst) else { fail("write") }
print("COMPOSE_OK \(outURL.path) \(W)x\(H)")
