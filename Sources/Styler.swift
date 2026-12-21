import AppKit
import CoreImage
import ImageIO
import ScreenCaptureKit

/// Puts a screenshot on a heavily blurred copy of the desktop wallpaper of
/// the display it came from, with padding, rounded corners and a soft shadow.
enum Styler {
    private static let ci = CIContext(options: [.cacheIntermediates: false])
    private static let lock = NSLock()
    private nonisolated(unsafe) static var wallpaperCache: [String: CGImage] = [:]

    static func compose(_ shot: CGImage, wallpaper live: CGImage?, scale: CGFloat, screen: NSScreen,
                        isWindow: Bool) -> CGImage {
        let w = CGFloat(shot.width), h = CGFloat(shot.height)
        let pad = max(28 * scale, (max(w, h) * (0.03 + Prefs.padding * 0.10)).rounded())
        let size = CGSize(width: w + pad * 2, height: h + pad * 2)
        let space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return shot }
        let full = CGRect(origin: .zero, size: size)
        ctx.interpolationQuality = .high

        // The display's wallpaper as it is on screen right now; else its file;
        // else the screenshot itself, blurred the same way.
        let source = live ?? wallpaper(for: screen) ?? shot
        if let bg = blurred(source, filling: size) {
            ctx.draw(bg, in: full)
        } else {
            ctx.setFillColor(CGColor(gray: 0.2, alpha: 1))
            ctx.fill(full)
        }

        let rect = CGRect(x: pad, y: pad, width: w, height: h)
        let shadow = CGColor(gray: 0, alpha: 0.45)
        if isWindow {
            // Window captures carry their own transparent rounded corners.
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -12 * scale), blur: 48 * scale, color: shadow)
            ctx.draw(shot, in: rect)
            ctx.restoreGState()
        } else {
            let radius = 10 * scale
            let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -12 * scale), blur: 48 * scale, color: shadow)
            ctx.addPath(path)
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fillPath()
            ctx.restoreGState()
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            ctx.draw(shot, in: rect)
            ctx.restoreGState()
        }
        return ctx.makeImage() ?? shot
    }

    /// The wallpaper as drawn on `screen`, captured from the window macOS
    /// draws it in. This works for aerial and dynamic wallpapers too, where
    /// NSWorkspace's desktopImageURL is often a stale or missing file.
    static func liveWallpaper(for screen: NSScreen) async -> CGImage? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        else { return nil }
        let frame = screen.frame
        let matches = content.windows.filter { w in
            let f = Coords.cocoa(fromCG: w.frame)
            return w.windowLayer < 0 && abs(f.minX - frame.minX) < 2 && abs(f.minY - frame.minY) < 2
                && abs(f.width - frame.width) < 2 && abs(f.height - frame.height) < 2
        }
        let window = matches.first { $0.title == "Wallpaper" }
            ?? matches.first { $0.owningApplication?.bundleIdentifier == "com.apple.wallpaper.agent" }
        guard let window else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        // It's blurred heavily, so a small copy is plenty and quick.
        let w = 960.0
        config.width = Int(w)
        config.height = Int(w * filter.contentRect.height / max(filter.contentRect.width, 1))
        config.showsCursor = false
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// The display's wallpaper file, read once and kept at a modest size.
    static func wallpaper(for screen: NSScreen) -> CGImage? {
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return nil }
        let key = url.path
        lock.lock(); defer { lock.unlock() }
        if let cached = wallpaperCache[key] { return cached }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue,
              let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        wallpaperCache = [key: image]
        return image
    }

    /// Aspect-fills `size` and blurs. The blur runs on a small copy: a blur
    /// this heavy hides the upscaling, and it keeps big displays fast.
    private static func blurred(_ image: CGImage, filling size: CGSize) -> CGImage? {
        let work = min(1, 720 / max(size.width, size.height))
        let target = CGSize(width: (size.width * work).rounded(), height: (size.height * work).rounded())
        var img = CIImage(cgImage: image)
        let s = max(target.width / img.extent.width, target.height / img.extent.height)
        img = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
        img = img.transformed(by: CGAffineTransform(translationX: (target.width - img.extent.width) / 2 - img.extent.minX,
                                                    y: (target.height - img.extent.height) / 2 - img.extent.minY))
        let sigma = max(target.width, target.height) * (0.01 + Prefs.blur * 0.05)
        img = img.clampedToExtent()
            .applyingGaussianBlur(sigma: sigma)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.15, kCIInputBrightnessKey: -0.02])
            .cropped(to: CGRect(origin: .zero, size: target))
        return ci.createCGImage(img, from: CGRect(origin: .zero, size: target))
    }
}
