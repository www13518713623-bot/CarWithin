import Foundation
import UIKit
import WebKit
import CoreVideo

/// 网页视频源（实验）：把 WKWebView 的页面画面定时抓取成 CVPixelBuffer，
/// 交给 CfmotoOutput 编码并推送到仪表（不走 CarPlay）。
final class WebVideoSource: NSObject {
    private let targetSize: CGSize
    private let onLog: (String) -> Void
    var onFrame: ((CVPixelBuffer) -> Void)?

    private var webView: WKWebView?
    private var window: UIWindow?
    private var timer: Timer?
    private var busy = false
    private var frameCount = 0

    init(targetSize: CGSize, onLog: @escaping (String) -> Void) {
        self.targetSize = CGSize(width: max(2, targetSize.width.rounded()),
                                 height: max(2, targetSize.height.rounded()))
        self.onLog = onLog
    }

    func start(url: URL) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.stopInternal()

            let frame = CGRect(origin: .zero, size: self.targetSize)
            let config = WKWebViewConfiguration()
            config.allowsInlineMediaPlayback = true
            let web = WKWebView(frame: frame, configuration: config)
            web.backgroundColor = .black
            web.isOpaque = true
            web.autoresizingMask = [.flexibleWidth, .flexibleHeight]

            let vc = UIViewController()
            vc.view.backgroundColor = .black
            vc.view.addSubview(web)

            let win = UIWindow(frame: frame)
            win.windowLevel = UIWindow.Level(rawValue: -1)
            if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
                win.windowScene = scene
            }
            win.rootViewController = vc
            win.isUserInteractionEnabled = false
            win.isHidden = false

            self.window = win
            self.webView = web
            web.load(URLRequest(url: url))

            let timer = Timer(timeInterval: 1.0 / 15.0, repeats: true) { [weak self] _ in
                self?.capture()
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            self.onLog("网页视频源已启动：\(url.absoluteString)")
        }
    }

    func stop() {
        DispatchQueue.main.async { [weak self] in self?.stopInternal() }
    }

    private func stopInternal() {
        timer?.invalidate()
        timer = nil
        webView?.stopLoading()
        webView?.removeFromSuperview()
        webView = nil
        window?.isHidden = true
        window = nil
        busy = false
        frameCount = 0
        onLog("网页视频源已停止")
    }

    private func capture() {
        guard !busy, let web = webView else { return }
        busy = true
        let config = WKSnapshotConfiguration()
        config.rect = CGRect(origin: .zero, size: targetSize)
        config.afterScreenUpdates = false
        web.takeSnapshot(with: config) { [weak self] image, error in
            guard let self else { return }
            self.busy = false
            if let error {
                if self.frameCount == 0 { self.onLog("网页抓帧失败：\(error.localizedDescription)") }
                return
            }
            guard let image, let buffer = Self.makePixelBuffer(from: image, size: self.targetSize) else { return }
            self.frameCount += 1
            if self.frameCount == 1 { self.onLog("网页视频源已抓到首帧") }
            self.onFrame?(buffer)
        }
    }

    private static func makePixelBuffer(from image: UIImage, size: CGSize) -> CVPixelBuffer? {
        let width = Int(size.width), height = Int(size.height)
        var pixelBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
                                         attrs as CFDictionary, &pixelBuffer)
        guard status == kCVReturnSuccess, let buffer = pixelBuffer, let cgImage = image.cgImage else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
            return nil
        }
        context.interpolationQuality = .medium
        context.setFillColor(UIColor.black.cgColor)
        context.fill(CGRect(origin: .zero, size: size))
        let imageSize = CGSize(width: cgImage.width, height: cgImage.height)
        let scale = min(size.width / imageSize.width, size.height / imageSize.height)
        let drawSize = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        context.draw(cgImage, in: CGRect(x: (size.width - drawSize.width) / 2,
                                         y: (size.height - drawSize.height) / 2,
                                         width: drawSize.width, height: drawSize.height))
        return buffer
    }
}
