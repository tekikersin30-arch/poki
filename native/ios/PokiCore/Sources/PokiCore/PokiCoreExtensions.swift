import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(ImageIO)
import ImageIO
#endif

// MARK: - Adım 7: AppAgent-style per-app element guide notes
extension SkillStore {
    @discardableResult
    public func recordElementGuide(
        app: String,
        elementLabel: String,
        action: String,
        outcome: String,
        by: String = "poki"
    ) -> MemoryNote? {
        let cleanApp = app.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanLabel = elementLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAction = action.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanOutcome = outcome.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanApp.isEmpty, !cleanLabel.isEmpty, !cleanOutcome.isEmpty else { return nil }

        if let existingPage = page(cleanApp) {
            if existingPage.isLocked { return nil }
            let prefix = "[Kılavuz] \"\(cleanLabel)\" (\(cleanAction))"
            if existingPage.lines.contains(where: { $0.text.hasPrefix(prefix) }) {
                return nil
            }
        }

        let line = "[Kılavuz] \"\(cleanLabel)\" (\(cleanAction)) -> \(cleanOutcome)"
        return remember(line, by: by, app: cleanApp)
    }
}

// MARK: - Adım 8: Region-crop optimization
extension PictureSketch {
    func croppedChangedRegion(
        in imageData: Data,
        from previous: PictureSketch,
        padding: Double = 0.04,
        quality: Double = 0.72
    ) -> Data? {
        #if canImport(CoreGraphics) && canImport(ImageIO)
        guard let diff = change(from: previous), diff.share > 0.01, diff.share < 0.65 else { return nil }
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }

        let w = Double(cgImage.width)
        let h = Double(cgImage.height)
        let left = max(0, diff.x - padding) * w
        let top = max(0, diff.y - padding) * h
        let right = min(1, diff.x + diff.width + padding) * w
        let bottom = min(1, diff.y + diff.height + padding) * h
        let rect = CGRect(x: left, y: top, width: max(1, right - left), height: max(1, bottom - top)).integral
        guard let cropped = cgImage.cropping(to: rect) else { return nil }

        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, cropped, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
        #else
        return nil
        #endif
    }
}

// MARK: - Adım 9: Fast typing for trusted first-party system apps
extension Humanize {
    static let fastTypingBundles: Set<String> = [
        "com.apple.mobilenotes",
        "com.apple.MobileSMS",
        "com.apple.mobilecal",
        "com.apple.reminders",
        "com.apple.Preferences",
        "com.apple.mobilemail",
        "com.apple.mobilesafari",
    ]

    func preferred(forBundleID bundleID: String?) -> Humanize {
        guard enabled, let bundleID, Self.fastTypingBundles.contains(bundleID) else { return self }
        return .off
    }
}
