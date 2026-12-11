import AppKit
import CoreGraphics
import Foundation
import XCTest

/// Image + filesystem helpers shared by the functional tests.
enum TestImages {
    /// Solid-colour RGBA image.
    static func solid(_ w: Int, _ h: Int, gray: CGFloat) -> CGImage {
        draw(w, h) { ctx in
            ctx.setFillColor(CGColor(gray: gray, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
    }

    /// White canvas with a deterministic black pattern (stripes + blocks).
    static func pattern(_ w: Int, _ h: Int, seed: Int = 0) -> CGImage {
        draw(w, h) { ctx in
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            var rng = SeededRNG(seed: UInt64(seed) &+ 12345)
            for _ in 0..<40 {
                let rw = Int(rng.next() % UInt64(max(1, w / 4))) + 4
                let rh = Int(rng.next() % UInt64(max(1, h / 4))) + 4
                let rx = Int(rng.next() % UInt64(max(1, w - rw)))
                let ry = Int(rng.next() % UInt64(max(1, h - rh)))
                ctx.fill(CGRect(x: rx, y: ry, width: rw, height: rh))
            }
        }
    }

    /// Black text on white, rendered with AppKit.
    static func text(_ string: String, size: CGFloat = 64, width: Int = 900, height: Int = 200) -> CGImage {
        draw(width, height) { ctx in
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let gc = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = gc
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: size, weight: .bold),
                .foregroundColor: NSColor.black,
            ]
            (string as NSString).draw(at: CGPoint(x: 30, y: CGFloat(height) / 2 - size / 2), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    static func draw(_ w: Int, _ h: Int, _ body: (CGContext) -> Void) -> CGImage {
        let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        body(ctx)
        return ctx.makeImage()!
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        let rep = NSBitmapImageRep(cgImage: image)
        try rep.representation(using: .png, properties: [:])!.write(to: url)
    }
}

struct SeededRNG {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state >> 33
    }
}

/// Test case base that points ProjectStore at a throw-away directory so no
/// test can touch the user's real project store.
class ProjectIsolatedTestCase: XCTestCase {
    var sandbox: URL!

    override func setUpWithError() throws {
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("AutoClickerFunctional-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        ProjectStore.rootOverride = sandbox.appendingPathComponent("projects", isDirectory: true)
    }

    override func tearDownWithError() throws {
        ProjectStore.rootOverride = nil
        try? FileManager.default.removeItem(at: sandbox)
    }
}
