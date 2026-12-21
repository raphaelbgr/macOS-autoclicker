// record.swift - records ONLY the given windows with ScreenCaptureKit into an H.264 .mp4.
//   record --out demo.mp4 --seconds 36 --windows <wid>,<wid> [--size 1920x1080] [--bg "#0B1030,#3A1C71"] [--ready-file f]
//   record --out demo.mp4 --seconds 36 --apps "OCR AutoClicker,Demo Desk,Control Centre" [--fit 1.0]   whole-display capture of just those apps' windows (shows the macOS window picker)
// The content filter includes just those windows, so nothing else on the desktop can appear.
// Frames are composited onto a gradient canvas at the requested size (no audio track).
import AVFoundation
import CoreImage
import ScreenCaptureKit

func die(_ s: String) -> Never { FileHandle.standardError.write(Data("RECORD_FAIL \(s)\n".utf8)); exit(1) }
var opt: [String: String] = [:]
var it = CommandLine.arguments.dropFirst().makeIterator()
while let k = it.next() { if k.hasPrefix("--"), let v = it.next() { opt[String(k.dropFirst(2))] = v } }
guard let outPath = opt["out"], let secs = Double(opt["seconds"] ?? ""), opt["windows"] != nil || opt["apps"] != nil else {
    die("usage: --out f --seconds n (--windows a,b | --apps \"A,B\")")
}
let wids = (opt["windows"] ?? "").split(separator: ",").compactMap { UInt32($0) }
let appNames = (opt["apps"] ?? "").split(separator: ",").map { String($0) }
let FIT = CGFloat(Double(opt["fit"] ?? "0.94") ?? 0.94)
let sizeParts = (opt["size"] ?? "1920x1080").split(separator: "x").compactMap { Int($0) }
let OW = sizeParts[0], OH = sizeParts[1]
func ci(_ hex: String) -> CIColor {
    let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
    return CIColor(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255)
}
let bgc = (opt["bg"] ?? "#0B1030,#3A1C71").split(separator: ",").map { String($0) }

final class Recorder: NSObject, SCStreamOutput {
    let writer: AVAssetWriter, input: AVAssetWriterInput, adaptor: AVAssetWriterInputPixelBufferAdaptor
    let ctx = CIContext(options: [.useSoftwareRenderer: false])
    var background: CIImage!
    var layout: CGAffineTransform = .identity
    var startPTS: CMTime?
    var frames = 0
    let queue = DispatchQueue(label: "record.frames")

    init(url: URL, srcSize: CGSize) {
        try? FileManager.default.removeItem(at: url)
        writer = try! AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: OW, AVVideoHeightKey: OH,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 6_000_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                                             AVVideoMaxKeyFrameIntervalKey: 60]])
        input.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: OW, kCVPixelBufferHeightKey as String: OH])
        writer.add(input)
        writer.startWriting()
        // Gradient canvas + fit transform (source scaled to fit inside 92% of the canvas, centred).
        let g = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: CGFloat(OH)), "inputPoint1": CIVector(x: CGFloat(OW), y: 0),
            "inputColor0": ci(bgc[0]), "inputColor1": ci(bgc.count > 1 ? bgc[1] : bgc[0])])!
        background = g.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: OW, height: OH))
        let s = min(CGFloat(OW) * FIT / srcSize.width, CGFloat(OH) * FIT / srcSize.height)
        layout = CGAffineTransform(scaleX: s, y: s).concatenating(
            CGAffineTransform(translationX: (CGFloat(OW) - srcSize.width * s) / 2, y: (CGFloat(OH) - srcSize.height * s) / 2))
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid, let px = CMSampleBufferGetImageBuffer(sb),
              let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = atts.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        if startPTS == nil { startPTS = pts; writer.startSession(atSourceTime: .zero) }
        guard input.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool else { return }
        var out: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
        guard let out else { return }
        let frame = CIImage(cvPixelBuffer: px).transformed(by: layout)
        ctx.render(frame.composited(over: background), to: out)
        if adaptor.append(out, withPresentationTime: CMTimeSubtract(pts, startPTS!)) { frames += 1 }
    }
}

Task {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let scale: CGFloat = 2
        let cfg = SCStreamConfiguration()
        let filter: SCContentFilter
        if !appNames.isEmpty {
            // whole display, only these applications' windows (everything else on the desktop stays out of the picture)
            let apps = content.applications.filter { appNames.contains($0.applicationName) }
            let required = appNames.filter { $0 != "Control Centre" }   // Control Centre only has windows while the picker is open
            guard required.allSatisfy({ n in apps.contains { $0.applicationName == n } }) else { die("applications not found: wanted \(appNames), have \(apps.map { $0.applicationName })") }
            guard let display = content.displays.first else { die("no display") }
            filter = SCContentFilter(display: display, including: apps, exceptingWindows: [])
            cfg.width = Int(display.frame.width * scale); cfg.height = Int(display.frame.height * scale)
        } else {
            let wins = content.windows.filter { wids.contains($0.windowID) }
            guard wins.count == wids.count else { die("windows not found: wanted \(wids), have \(wins.map { $0.windowID })") }
            guard let display = content.displays.first(where: { d in wins.allSatisfy { d.frame.intersects($0.frame) } }) ?? content.displays.first
            else { die("no display") }
            var union = wins[0].frame
            for w in wins.dropFirst() { union = union.union(w.frame) }
            union = union.insetBy(dx: -24, dy: -24).intersection(display.frame)   // margin for window shadows
            cfg.sourceRect = CGRect(x: union.minX - display.frame.minX, y: union.minY - display.frame.minY, width: union.width, height: union.height)
            cfg.width = Int(union.width * scale); cfg.height = Int(union.height * scale)
            filter = SCContentFilter(display: display, including: wins)
        }
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        cfg.showsCursor = true
        cfg.queueDepth = 6
        let rec = Recorder(url: URL(fileURLWithPath: outPath), srcSize: CGSize(width: cfg.width, height: cfg.height))
        let stream = SCStream(filter: filter, configuration: cfg, delegate: nil)
        try stream.addStreamOutput(rec, type: .screen, sampleHandlerQueue: rec.queue)
        try await stream.startCapture()
        if let rf = opt["ready-file"] { FileManager.default.createFile(atPath: rf, contents: Data("ready".utf8)) }
        try await Task.sleep(nanoseconds: UInt64(secs * 1e9))
        try await stream.stopCapture()
        rec.queue.sync {}
        rec.input.markAsFinished()
        await rec.writer.finishWriting()
        if rec.writer.status != .completed { die("writer: \(String(describing: rec.writer.error))") }
        print("RECORD_OK frames=\(rec.frames) out=\(outPath)")
        exit(0)
    } catch { die("\(error)") }
}
RunLoop.main.run()
