import Foundation

// MARK: - PokiAgent · Screen (README rules 2 and 4: Set-of-Mark, Safe Inner Point, settle)
//
// AX tree first. When the tree is thin (a game, a Canvas, a WKWebView that reports
// nothing) the picture's OCR boxes are used instead. Every interactive element is numbered
// from 1 on every look; the previous map is thrown away before a new one is built.

public enum PokiSafePoint {
    /// The Dynamic Island and the top status bar: nothing there is an app control.
    public static let topMask: Double = 0.065
    /// The home indicator area.
    public static let bottomMask: Double = 0.96

    /// A point inside `target` that is as far as possible from its neighbours: a 5x5 inner
    /// grid, the corners pulled 15 % inwards, the top and bottom system bands masked out.
    public static func compute(for target: PokiRect, neighbors: [PokiRect], screen: PokiSize) -> PokiPoint {
        let insetX = min(target.width * 0.15, 0.02 * screen.width)
        let insetY = min(target.height * 0.15, 0.015 * screen.height)
        let inset = target.insetBy(dx: insetX, dy: insetY)
        let active = inset.isEmpty ? target : inset
        var best = active.centre
        var bestClearance = -1.0
        for ix in 0...4 {
            for iy in 0...4 {
                let px = active.x + active.width * (Double(ix) / 4.0)
                let py = active.y + active.height * (Double(iy) / 4.0)
                if py / screen.height < topMask || py / screen.height > bottomMask { continue }
                var minDist = Double.greatestFiniteMagnitude
                for n in neighbors where n != target {
                    let dx = max(n.x - px, 0, px - n.maxX)
                    let dy = max(n.y - py, 0, py - n.maxY)
                    minDist = min(minDist, (dx * dx + dy * dy).squareRoot())
                }
                if minDist > bestClearance {
                    bestClearance = minDist
                    best = PokiPoint(x: px, y: py)
                }
            }
        }
        // A target wholly under the system bands falls back to its centre, kept on screen.
        best.x = min(max(best.x, 1), screen.width - 1)
        best.y = min(max(best.y, screen.height * topMask), screen.height * bottomMask)
        return best
    }

    /// True when a rectangle lies wholly inside the Dynamic Island / status bar band or the
    /// home-indicator band: such an element is not offered to the model.
    public static func isMasked(_ rect: PokiRect, screen: PokiSize) -> Bool {
        guard screen.height > 0 else { return false }
        if rect.maxY <= screen.height * topMask { return true }
        if rect.y >= screen.height * bottomMask { return true }
        // The Dynamic Island itself: the middle half of the top 64 pt.
        if rect.maxY <= 64, screen.width < 1000,
           rect.x + rect.width / 2 > screen.width / 4, rect.x + rect.width / 2 < screen.width * 3 / 4 {
            return true
        }
        return false
    }
}

public enum PokiRole {
    /// Types that take a tap of their own. Containers (Alert, Sheet, ScrollView, …) do not.
    public static let interactive: Set<String> = [
        "Button", "Link", "TextField", "SecureTextField", "SearchField", "TextArea", "TextView",
        "Switch", "Slider", "SegmentedControl", "Tab", "Cell", "CollectionViewCell", "TableCell",
        "MenuItem", "MenuButton", "NavigationBar", "Toolbar", "TabBar", "Picker", "PickerWheel",
        "Stepper", "PageIndicator", "WebView", "Image", "StaticText", "Icon", "Toggle", "CheckBox",
        "RadioButton", "ComboBox"
    ]
    public static let containers: Set<String> = [
        "Application", "Window", "Other", "Group", "Table", "CollectionView", "ScrollView",
        "Alert", "Dialog", "Popover", "Sheet", "List"
    ]
    /// Controls that show a spinner while something is loading.
    public static let loadingRoles: Set<String> = ["ActivityIndicator", "ProgressView", "ProgressIndicator"]
    public static let textInputRoles: Set<String> = ["TextField", "SecureTextField", "SearchField", "TextArea", "TextView"]
}

/// Turns one raw look into a numbered map. Stateless on purpose: each call is a fresh map
/// from 1, so the previous SoM image and element map can never leak into the next step.
public enum PokiScreenNumberer {
    /// A coarse 12 x 24 grid bucket: the "where" of a control that survives a page refresh.
    public static func bucket(of rect: PokiRect, screen: PokiSize) -> String {
        let gx = max(0, min(11, Int(rect.centre.x / max(1, screen.width) * 12)))
        let gy = max(0, min(23, Int(rect.centre.y / max(1, screen.height) * 24)))
        return "\(gx)x\(gy)"
    }

    public static func stableKey(normalizedLabel: String, role: String, rect: PokiRect, screen: PokiSize) -> String {
        "\(normalizedLabel)|\(role)|\(bucket(of: rect, screen: screen))"
    }

    /// Number the elements, prefer AX over OCR for the same place, drop masked and
    /// blacklisted ones.
    public static func number(
        _ raw: PokiRawScreen,
        blacklisted: Set<String> = []
    ) -> [PokiElement] {
        let screen = raw.screenSize
        let ax = raw.elements.filter { !$0.fromPicture }
        let ocr = raw.elements.filter { $0.fromPicture }
        // OCR is the fallback: only for surfaces the AX tree gave nothing for.
        let axCoversScreen = ax.contains { $0.role == "WebView" || $0.role == "CollectionView" } && ax.count >= 6
        var candidates: [PokiRawElement] = []
        if axCoversScreen || ocr.isEmpty { candidates = ax }
        else if ax.isEmpty { candidates = ocr }
        else {
            candidates = ax
            for o in ocr where !ax.contains(where: { $0.frame.intersects(o.frame) && !$0.label.isEmpty }) {
                candidates.append(o)
            }
        }
        var seen = Set<String>()
        var out: [PokiElement] = []
        var acceptedRects: [PokiRect] = []
        for e in candidates {
            if e.frame.width < 1 || e.frame.height < 1 { continue }
            if PokiSafePoint.isMasked(e.frame, screen: screen) { continue }
            let label = e.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = e.value?.trimmingCharacters(in: .whitespacesAndNewlines)
            // An unlabeled, untappable picture is noise.
            let isUseful = !label.isEmpty || !(value ?? "").isEmpty
                || e.role == "TextField" || e.role == "SecureTextField" || e.role == "SearchField"
                || e.role == "WebView"
            guard isUseful else { continue }
            let role = e.role.isEmpty ? "Other" : e.role
            let normLabel = PokiTextNormalizer.normalize(label.isEmpty ? (value ?? "") : label)
            let key = stableKey(normalizedLabel: normLabel, role: role, rect: e.frame, screen: screen)
            let dupKey = "\(key)|\(Int(e.frame.centre.x))|\(Int(e.frame.centre.y))"
            guard seen.insert(dupKey).inserted else { continue }
            if blacklisted.contains(key) { continue }
            let safe = PokiSafePoint.compute(for: e.frame, neighbors: acceptedRects + [e.frame], screen: screen)
            acceptedRects.append(e.frame)
            out.append(PokiElement(
                id: out.count + 1,
                label: label.isEmpty ? (value ?? "") : label,
                role: role,
                frame: e.frame,
                safePoint: safe,
                value: e.value,
                fromPicture: e.fromPicture,
                stableKey: key
            ))
        }
        return out
    }
}

/// A loading spinner on screen: an AX ProgressView/ActivityIndicator, or a screenshot that
/// keeps changing. The loop must not count a stall while this is true (README rule 4).
public enum PokiLoadingDetector {
    public static func isLoading(elements: [PokiElement], isAnimating: Bool) -> Bool {
        if isAnimating { return true }
        return elements.contains { PokiRole.loadingRoles.contains($0.role) }
    }
}

/// One-line facts worth keeping after the screen is released (a code, a name, an amount).
public enum PokiCriticalNote {
    public static func extract(from elements: [PokiElement]) -> String? {
        for e in elements {
            let text = (e.value ?? e.label).trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= 3 else { continue }
            if looksLikeCode(text) { return "kod: \(text)" }
            if looksLikeAmount(text) { return "tutar: \(text)" }
        }
        return nil
    }

    static func looksLikeCode(_ text: String) -> Bool {
        let digits = text.filter(\.isNumber).count
        let letters = text.filter(\.isLetter).count
        guard digits >= 4, text.count <= 12, letters + digits >= text.count - 2 else { return false }
        return digits >= letters
    }

    static func looksLikeAmount(_ text: String) -> Bool {
        let lower = text.lowercased()
        return (lower.contains("₺") || lower.contains("tl") || lower.contains("$") || lower.contains("€"))
            && text.contains(where: \.isNumber)
    }
}

/// Waits until the screen is still: two consecutive frames differ by less than 0.8 % of the
/// unmasked cells (status bar and home indicator are masked in `PokiFrame.difference`) and
/// no loading indicator is on screen.
public actor PokiSettleDetector {
    public var threshold: Double
    public var sampleInterval: Double
    public var requiredStillSamples: Int
    public var maxWaitSeconds: Double

    public init(threshold: Double = 0.008, sampleInterval: Double = 0.25,
                requiredStillSamples: Int = 2, maxWaitSeconds: Double = 8.0) {
        self.threshold = threshold
        self.sampleInterval = sampleInterval
        self.requiredStillSamples = requiredStillSamples
        self.maxWaitSeconds = maxWaitSeconds
    }

    /// Called after every move. Returns the settled raw screen (the last one read).
    public func settle(driver: PokiDeviceDriver, first: PokiRawScreen? = nil) async throws -> PokiRawScreen {
        var previous = first ?? (try await driver.readScreen(timeout: 6))
        let deadline = Date().addingTimeInterval(maxWaitSeconds)
        var still = 0
        while Date() < deadline {
            if PokiLoadingDetector.isLoading(
                elements: previous.elements.map { PokiElement(id: 0, label: $0.label, role: $0.role,
                                                              frame: $0.frame, safePoint: $0.frame.centre,
                                                              value: $0.value, fromPicture: $0.fromPicture,
                                                              stableKey: "") },
                isAnimating: previous.isAnimating) {
                still = 0
                try? await Task.sleep(nanoseconds: UInt64(sampleInterval * 1_000_000_000))
                previous = try await driver.readScreen(timeout: 6)
                continue
            }
            try? await Task.sleep(nanoseconds: UInt64(sampleInterval * 1_000_000_000))
            let next = try await driver.readScreen(timeout: 6)
            let diff: Double
            if let a = previous.frame, let b = next.frame {
                diff = a.difference(from: b)
            } else {
                diff = previous.imageHash == next.imageHash ? 0 : 1
            }
            if diff < threshold && !next.isAnimating {
                still += 1
                if still >= requiredStillSamples { return next }
            } else {
                still = 0
            }
            previous = next
        }
        return previous
    }
}

/// Reads the screen through a driver and returns the numbered snapshot the model sees.
public actor PokiScreenReader {
    private let driver: PokiDeviceDriver
    private let settleDetector: PokiSettleDetector
    /// (normalizedLabel, role, grid bucket) keys the backtracker blacklisted, refreshed by
    /// the loop before each look.
    private var blacklist: Set<String> = []

    public init(driver: PokiDeviceDriver, settleDetector: PokiSettleDetector = PokiSettleDetector()) {
        self.driver = driver
        self.settleDetector = settleDetector
    }

    public func setBlacklist(_ keys: Set<String>) { blacklist = keys }

    /// One numbered look. The previous map is not kept: this is the whole of the state.
    public func look(timeout: Double = 6) async throws -> PokiSnapshot {
        let raw = try await driver.readScreen(timeout: timeout)
        let numbered = PokiScreenNumberer.number(raw, blacklisted: blacklist)
        return PokiSnapshot(
            imageHash: raw.imageHash,
            isAnimating: raw.isAnimating || PokiLoadingDetector.isLoading(elements: numbered, isAnimating: false),
            elements: numbered,
            bundleID: raw.bundleID,
            appName: raw.appName,
            isLockedOrProtected: raw.isLockedOrProtected,
            isBlankOrCensored: raw.isBlankOrCensored || PokiScreenNumberer.isBlank(raw),
            frame: raw.frame
        )
    }

    /// After a move: wait for the screen to settle, then number it afresh.
    public func lookAfterMove(previous: PokiRawScreen? = nil) async throws -> PokiSnapshot {
        let settled = try await settleDetector.settle(driver: driver, first: previous)
        let numbered = PokiScreenNumberer.number(settled, blacklisted: blacklist)
        return PokiSnapshot(
            imageHash: settled.imageHash,
            isAnimating: false,
            elements: numbered,
            bundleID: settled.bundleID,
            appName: settled.appName,
            isLockedOrProtected: settled.isLockedOrProtected,
            isBlankOrCensored: settled.isBlankOrCensored || PokiScreenNumberer.isBlank(settled),
            frame: settled.frame
        )
    }
}

public extension PokiScreenNumberer {
    /// A black screenshot: a passcode, Apple Pay or a DRM surface. The loop hands it to the
    /// owner instead of guessing (README rule 2d).
    static func isBlank(_ raw: PokiRawScreen) -> Bool {
        guard let f = raw.frame, !f.cells.isEmpty else { return false }
        let mean = f.cells.reduce(0.0) { $0 + Double($1) } / Double(f.cells.count)
        let variance = f.cells.reduce(0.0) { $0 + pow(Double($1) - mean, 2) } / Double(f.cells.count)
        return mean < 12 && variance < 40
    }
}
