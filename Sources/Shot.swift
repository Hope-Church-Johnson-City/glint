import AppKit
import ImageIO
import UniformTypeIdentifiers

/// One screenshot: the raw capture, the styled image people keep, and its
/// file name, which the on-device model works out in the background.
@MainActor
final class Shot {
    let raw: CGImage
    let image: CGImage
    let scale: CGFloat
    let context: CaptureContext
    let date = Date()
    private(set) var aiName: String?
    private(set) var naming = false
    var onNameChange: (() -> Void)?

    init(raw: CGImage, image: CGImage, scale: CGFloat, context: CaptureContext) {
        self.raw = raw
        self.image = image
        self.scale = scale
        self.context = context
    }

    var fallbackName: String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' h.mm.ss a"
        return "Screenshot " + f.string(from: date)
    }

    /// The name to use right now: the model's if it has answered.
    var currentName: String { aiName ?? fallbackName }

    func startNaming() {
        guard Prefs.aiNaming else { return }
        naming = true
        let raw = raw, context = context
        Task {
            let name = await Task.detached(priority: .userInitiated) {
                await Namer.name(for: raw, context: context)
            }.value
            aiName = name
            naming = false
            onNameChange?()
        }
    }

    /// Waits for the model (up to 10 s) so a quick Save still gets a real name.
    func resolvedName() async -> String {
        var waited = 0
        while naming, waited < 100 {
            try? await Task.sleep(for: .milliseconds(100))
            waited += 1
        }
        return currentName
    }

    func pngData(styled: Bool = true) -> Data? {
        let img = styled ? image : raw
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        // 144 dpi on Retina, so apps show it at its real size, not doubled.
        let dpi = 72 * scale
        let props: [CFString: Any] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    func copyToClipboard(styled: Bool = true) {
        guard let data = pngData(styled: styled) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(data, forType: .png)
        if let rep = NSBitmapImageRep(data: data), let tiff = rep.tiffRepresentation {
            pb.setData(tiff, forType: .tiff)
        }
    }

    /// Saves into `folder` under the model's name, adding " 2", " 3"… if taken.
    func save(to folder: URL) async throws -> URL {
        let name = await resolvedName()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = Self.unique(name, in: folder)
        try write(to: url)
        return url
    }

    func write(to url: URL, styled: Bool = true) throws {
        guard let data = pngData(styled: styled) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url, options: .atomic)
    }

    /// A copy in Caches, for dragging into other apps and opening in Preview.
    func temporaryFile() throws -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Glint/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(currentName + ".png")
        try write(to: url)
        return url
    }

    static func unique(_ name: String, in folder: URL) -> URL {
        var url = folder.appendingPathComponent(name + ".png")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(name) \(n).png")
            n += 1
        }
        return url
    }

    /// Clears drag and Preview copies from earlier runs.
    static func clearTemporaryFiles() {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Glint", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
    }
}
