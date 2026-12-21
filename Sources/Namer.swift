import AppKit
import FoundationModels
import Vision

/// Names screenshots with Apple's on-device model: it sees the picture, the
/// text Vision reads from it, and the app and window it came from. Nothing
/// leaves the Mac.
enum Namer {
    static var availabilityNote: String {
        switch SystemLanguageModel.default.availability {
        case .available:
            return "Uses Apple's on-device model. Nothing leaves this Mac."
        case .unavailable(.appleIntelligenceNotEnabled):
            return "Turn on Apple Intelligence in System Settings to use this."
        case .unavailable(.modelNotReady):
            return "The on-device model is still downloading."
        case .unavailable(.deviceNotEligible):
            return "This Mac can't run the on-device model."
        case .unavailable:
            return "The on-device model isn't available."
        }
    }

    static func name(for image: CGImage, context: CaptureContext) async -> String? {
        guard case .available = SystemLanguageModel.default.availability else { return nil }
        let small = downscale(image, maxPixels: 1024)
        let text = await readText(downscale(image, maxPixels: 2400))

        var prompt = "Name this screenshot."
        if let app = context.appName { prompt += "\nApp: \(app)" }
        if let title = context.windowTitle { prompt += "\nWindow title: \(title)" }
        if !text.isEmpty { prompt += "\nText in the screenshot:\n\(text)" }

        let session = LanguageModelSession(instructions: """
            You name screenshot files. Reply with only the file name: 2 to 6 words in Title Case that say \
            what the screenshot shows, such as the page, document, conversation or setting. Be specific. \
            Use the app name only if it helps. No file extension, no date, no quotes, no punctuation.
            """)
        do {
            let response = try await session.respond(options: GenerationOptions(temperature: 0.2, maximumResponseTokens: 30)) {
                prompt
                Attachment(small)
            }
            return clean(response.content)
        } catch {
            return nil
        }
    }

    static func clean(_ raw: String) -> String? {
        var s = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        if s.lowercased().hasSuffix(".png") { s = String(s.dropLast(4)) }
        let banned = CharacterSet(charactersIn: "\"'`*:/\\<>|?.,;!#[](){}“”‘’")
        s = String(s.unicodeScalars.filter { !banned.contains($0) })
        let words = s.split(whereSeparator: \.isWhitespace).prefix(8)
        s = words.joined(separator: " ")
        if s.count > 70 { s = String(s.prefix(70)).trimmingCharacters(in: .whitespaces) }
        return s.isEmpty ? nil : s
    }

    private static func readText(_ image: CGImage) async -> String {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .fast
        guard let observations = try? await request.perform(on: image) else { return "" }
        var lines: [String] = []
        var total = 0
        for o in observations {
            guard let line = o.topCandidates(1).first?.string, line.count > 1 else { continue }
            lines.append(line)
            total += line.count
            if total > 700 { break }
        }
        return lines.joined(separator: "\n")
    }

    static func downscale(_ image: CGImage, maxPixels: CGFloat) -> CGImage {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let s = min(1, maxPixels / max(w, h))
        guard s < 1 else { return image }
        let size = CGSize(width: (w * s).rounded(), height: (h * s).rounded())
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(origin: .zero, size: size))
        return ctx.makeImage() ?? image
    }
}
