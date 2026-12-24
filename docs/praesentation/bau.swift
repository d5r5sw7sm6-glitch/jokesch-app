// swiftc -O bau.swift -o bau ; ./bau quellen ; ./bau folien ; ./bau film
import AppKit
import AVFoundation
import WebKit
let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath) // .../Tagung-Praesentation/bau
let root = here.deletingLastPathComponent(), raw = root.appending(path: "ergebnis/roh.mp4")
func jpg(_ i: Int) -> URL { here.appending(path: String(format: "frames/%04d.jpg", i)) }
@MainActor final class Page: NSObject, WKNavigationDelegate {
    let web: WKWebView; let win: NSWindow; var done: CheckedContinuation<Void, Never>?
    override init() {
        let r = NSRect(x: 0, y: 0, width: 1920, height: 1080)
        web = WKWebView(frame: r); win = NSWindow(contentRect: r, styleMask: .borderless, backing: .buffered, defer: false)
        super.init(); win.contentView = web; web.navigationDelegate = self
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { done?.resume(); done = nil }
    func load() async { await withCheckedContinuation { done = $0; web.loadFileURL(here.appending(path: "deck.html"), allowingReadAccessTo: root) } }
    func js(_ s: String) async throws -> Any? { try await web.callAsyncJavaScript(s, arguments: [:], in: nil, contentWorld: .page) }
    func snap(_ w: Int, _ h: Int) async throws -> CGImage {
        let c = WKSnapshotConfiguration(); c.afterScreenUpdates = true; c.snapshotWidth = 1920
        let img = try await web.takeSnapshot(configuration: c)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.interpolationQuality = .high
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        img.draw(in: NSRect(x: 0, y: 0, width: w, height: h)); return ctx.makeImage()!
    }
}
func png(_ i: CGImage, _ u: URL) throws { try NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])!.write(to: u) }
@MainActor func run() async throws {
    let p = Page(); await p.load()
    switch CommandLine.arguments.last! {
    case "quellen":
        let t = try await p.js("return QUELLEN()") as! [Double]
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: raw)); g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        try FileManager.default.createDirectory(at: here.appending(path: "frames"), withIntermediateDirectories: true)
        for (i, s) in t.enumerated() {
            let c = try await g.image(at: CMTime(seconds: s, preferredTimescale: 600)).image
            try NSBitmapImageRep(cgImage: c).representation(using: .jpeg, properties: [.compressionFactor: 0.92])!.write(to: jpg(i))
        }
    case "folien":
        for k in ["f1", "f2", "f4", "f5", "f6"] { _ = try await p.js("return await folie('\(k)')"); try png(await p.snap(3840, 2160), here.appending(path: "\(k).png")) }
    default:
        let n = try await p.js("return await film()") as! Int
        let out = here.appending(path: "Jokesch-App-Teaser.mp4"); try? FileManager.default.removeItem(at: out)
        let w = try AVAssetWriter(outputURL: out, fileType: .mp4)
        let inp = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 1920, AVVideoHeightKey: 1080,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 14_000_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel]])
        let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: inp, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 1920, kCVPixelBufferHeightKey as String: 1080])
        w.add(inp); w.startWriting(); w.startSession(atSourceTime: .zero)
        for i in 0..<n {
            _ = try await p.js("return await bild(\(i))")
            let c = try await p.snap(1920, 1080)
            if [0, 45, 75, 105, 135, 170, 195, 230, 255, 299].contains(i) { try png(c, here.appending(path: "pruef-\(i).png")) }
            var b: CVPixelBuffer?; CVPixelBufferPoolCreatePixelBuffer(nil, ad.pixelBufferPool!, &b); CVPixelBufferLockBaseAddress(b!, [])
            CGContext(data: CVPixelBufferGetBaseAddress(b!), width: 1920, height: 1080, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(b!), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!.draw(c, in: CGRect(x: 0, y: 0, width: 1920, height: 1080))
            CVPixelBufferUnlockBaseAddress(b!, [])
            while !inp.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            ad.append(b!, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        inp.markAsFinished(); await w.finishWriting(); print(w.status == .completed ? "fertig" : "\(w.error!)")
    }
}
let app = NSApplication.shared; app.setActivationPolicy(.accessory)
Task { @MainActor in do { try await run() } catch { print("Fehler:", error); exit(1) }; exit(0) }
app.run()
