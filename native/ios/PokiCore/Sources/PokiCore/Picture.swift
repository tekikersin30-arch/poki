import Foundation
#if canImport(CoreGraphics) && canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

/// A coarse look at a screenshot: the picture as a small grid of grey levels, so two reads can be
/// told apart by what a person would call a change, not by a pixel. A scroll indicator fading out,
/// a cursor blinking or the clock ticking moves a few cells a little; a sheet, a photo or a page
/// coming in moves many cells a lot.
struct PictureSketch: Equatable {
    static let columns = 32, rows = 64
    var cells: [UInt8]
    /// The exact bytes, where the picture cannot be decoded (Linux): then only sameness is known.
    var hash: UInt64?

    /// How the picture differs from another: the share of cells that moved by more than 12 of 255,
    /// and the box holding all of them, in parts of the width and height (0 to 1). nil where only
    /// sameness is known (hashed).
    struct Change: Equatable { var share: Double; var x: Double, y: Double, width: Double, height: Double }
    func change(from other: PictureSketch) -> Change? {
        guard hash == nil, other.hash == nil, cells.count == other.cells.count, !cells.isEmpty else { return nil }
        var moved = 0, left = Self.columns, right = -1, top = Self.rows, bottom = -1
        for (i, (a, b)) in zip(cells, other.cells).enumerated() where abs(Int(a) - Int(b)) > 12 {
            moved += 1
            let column = i % Self.columns, row = i / Self.columns
            left = min(left, column); right = max(right, column); top = min(top, row); bottom = max(bottom, row)
        }
        guard moved > 0 else { return Change(share: 0, x: 0, y: 0, width: 0, height: 0) }
        return Change(share: Double(moved) / Double(cells.count), x: Double(left) / Double(Self.columns), y: Double(top) / Double(Self.rows),
                      width: Double(right - left + 1) / Double(Self.columns), height: Double(bottom - top + 1) / Double(Self.rows))
    }

    /// Whether a person would see a change: over 1 % of the cells differ by more than 12 of 255.
    func differs(from other: PictureSketch) -> Bool {
        if let hash, let o = other.hash { return hash != o }
        guard let change = change(from: other) else { return true }
        return change.share > 0.01
    }

    func differs(from other: PictureSketch, inside frame: Rect, on screen: ScreenSize) -> Bool? {
        guard cells.count == Self.columns * Self.rows, other.cells.count == cells.count else { return nil }
        var sawCell = false
        for (index, (a, b)) in zip(cells, other.cells).enumerated() {
            let x = (Double(index % Self.columns) + 0.5) * screen.width / Double(Self.columns)
            let y = (Double(index / Self.columns) + 0.5) * screen.height / Double(Self.rows)
            guard frame.contains((x, y)) else { continue }
            sawCell = true
            if abs(Int(a) - Int(b)) > 12 { return true }
        }
        return sawCell ? false : nil
    }

    init(png: Data) {
        #if canImport(CoreGraphics) && canImport(ImageIO)
        if let source = CGImageSourceCreateWithData(png as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
           let context = CGContext(data: nil, width: Self.columns, height: Self.rows, bitsPerComponent: 8, bytesPerRow: Self.columns, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) {
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: Self.columns, height: Self.rows))
            if let data = context.data {
                cells = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: Self.columns * Self.rows))
                hash = nil
                return
            }
        }
        #endif
        cells = []
        hash = fingerprint(png)
    }
}

// MARK: - Region-crop optimization (send only the changed screen rectangle)
extension PictureSketch {
    /// Crops only the changed bounding box between `previous` and `self` into a compact JPEG.
    /// Returns `nil` if the change covers >65% of the screen or on Linux where CoreGraphics is absent.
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
