import Foundation

// MARK: - PokiAgent · WDADriver (the real device side, on PokiCore's Runner)
//
// `PokiDeviceDriver` is the seam (Core.swift). This is the WebDriverAgent implementation:
// it speaks WDA's endpoints through PokiCore's `Runner` (one session, its own deadlines,
// its retry on a lost session). iPhone Mirroring or a USB HID bridge can be dropped in
// instead by implementing the same protocol.
//
// Only `Runner.raw` / `Runner.call` are used, both public, so this compiles in the
// PokiAgent target without touching PokiCore's internals.

public final class PokiWDADriver: PokiDeviceDriver, @unchecked Sendable {
    private let runner: Runner
    /// The app's own inventory (InstalledApps); WDA cannot list installed apps.
    public var appInventory: (@Sendable () async -> [(bundleId: String, name: String)])?
    /// Optional: the app can turn a screenshot's PNG into a coarse grid (ImageIO on iOS) so
    /// the settle detector can mask the status bar and the caret. Without it the settle
    /// detector compares screenshot hashes.
    public var frameFromPNG: (@Sendable (Data) -> PokiFrame?)?

    public init(runner: Runner) {
        self.runner = runner
    }

    // MARK: Read

    public func readScreen(timeout: Double) async throws -> PokiRawScreen {
        let size = try? await runner.raw("GET", "/wda/screen", timeout: min(timeout, 3))
        let screenSize = PokiSize(
            width: size?["screenSize"]?["width"]?.double ?? 402,
            height: size?["screenSize"]?["height"]?.double ?? 874
        )
        let source = try? await runner.raw("GET", "/source?format=json", timeout: timeout)
        var elements: [PokiRawElement] = []
        if let root = source?["value"] ?? source {
            flatten(root, depth: 0, into: &elements)
        }
        let info = try? await runner.raw("GET", "/wda/activeAppInfo", timeout: min(timeout, 3))
        let bundleID = info?["bundleId"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let appName = info?["name"]?.string
        let png = try? await runner.raw("GET", "/screenshot", timeout: timeout)
        let base64 = png?["value"]?.string ?? png?.string
        let data = base64.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
        let springboard = bundleID == "com.apple.springboard"
        let locked = springboard && elements.contains { e in
            e.role == "SecureTextField" || e.role == "Passcode" || e.role == "LockScreen"
        }
        let animating = elements.contains { ["ActivityIndicator", "ProgressView", "ProgressIndicator"].contains($0.role) }
        let blank = base64 != nil && data == nil
        return PokiRawScreen(
            elements: elements,
            imageHash: data.map(Self.fnv1a) ?? "",
            isAnimating: animating,
            bundleID: bundleID,
            appName: appName,
            isLockedOrProtected: locked,
            isBlankOrCensored: blank,
            frame: data.flatMap { frameFromPNG?($0) },
            screenSize: screenSize
        )
    }

    private func flatten(_ node: JSON, depth: Int, into out: inout [PokiRawElement]) {
        guard let type = node["type"]?.string else { return }
        let role = type.replacingOccurrences(of: "XCUIElementType", with: "")
        let r = node["rect"]
        let frame = PokiRect(
            x: r?["x"]?.double ?? 0,
            y: r?["y"]?.double ?? 0,
            width: r?["width"]?.double ?? 0,
            height: r?["height"]?.double ?? 0
        )
        if depth > 0, frame.width > 0, frame.height > 0, role != "Application" {
            let label = node["label"]?.string ?? node["name"]?.string ?? ""
            let value = node["value"]?.string
            out.append(PokiRawElement(label: label, role: role, value: value, frame: frame, fromPicture: false))
        }
        for child in node["children"]?.array ?? [] {
            flatten(child, depth: depth + 1, into: &out)
        }
    }

    // MARK: Actions (one gesture each, never chained)

    public func tap(_ point: PokiPoint) async throws {
        _ = try await runner.call("POST", "/wda/tap", ["x": .number(point.x), "y": .number(point.y)], timeout: 3)
    }

    public func doubleTap(_ point: PokiPoint) async throws {
        _ = try await runner.call("POST", "/wda/doubleTap", ["x": .number(point.x), "y": .number(point.y)], timeout: 3)
    }

    public func longPress(_ point: PokiPoint, seconds: Double) async throws {
        _ = try await runner.call("POST", "/wda/touchAndHold",
                                  ["x": .number(point.x), "y": .number(point.y), "duration": .number(seconds)],
                                  timeout: 3 + seconds)
    }

    public func swipe(from: PokiPoint, to: PokiPoint) async throws {
        let distance = max(1, (pow(to.x - from.x, 2) + pow(to.y - from.y, 2)).squareRoot())
        let velocity = distance / 0.25
        _ = try await runner.call("POST", "/wda/pressAndDragWithVelocity", [
            "fromX": .number(from.x), "fromY": .number(from.y),
            "toX": .number(to.x), "toY": .number(to.y),
            "pressDuration": .number(0), "holdDuration": .number(0),
            "velocity": .number(velocity.rounded())
        ], timeout: 6, countsAsMiss: false)
    }

    public func typeText(_ text: String) async throws {
        let keys: [JSON] = text.map { .string(String($0)) }
        _ = try await runner.call("POST", "/wda/keys", ["value": .array(keys)], timeout: 3 + Double(text.count) * 0.05)
    }

    // MARK: Pasteboard (WDA's setPasteboard / getPasteboard)

    public func readClipboard() async throws -> String? {
        guard let answer = try? await runner.raw("GET", "/wda/getPasteboard", timeout: 3),
              let base64 = answer["value"]?.string ?? answer.string,
              let data = Data(base64Encoded: base64) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func writeClipboard(_ text: String?) async throws {
        let payload = text ?? ""
        let base64 = Data(payload.utf8).base64EncodedString()
        _ = try? await runner.raw("POST", "/wda/setPasteboard",
                                  ["content": .string(base64), "contentType": .string("plaintext")], timeout: 3)
    }

    /// iOS's "Yapıştırmaya İzin Ver" / "Allow Paste" prompt: the AX button first, then the
    /// known system-alert button position through a plain tap (the SpringBoard freeze the
    /// README describes).
    public func dismissAllowPasteAlert() async -> Bool {
        let screen = try? await readScreen(timeout: 4)
        guard let elements = screen?.elements else { return false }
        let labels = ["izinver", "allowpaste", "yapistirmayaizinver", "allow", "izinverpaste"]
        if let button = elements.first(where: { e in
            let norm = PokiTextNormalizer.normalize(e.label)
            return labels.contains(norm) || norm.contains("izinver") || norm.contains("allowpaste")
        }) {
            try? await tap(button.frame.centre)
            return true
        }
        return false
    }

    // MARK: Launch and inventory

    public func launch(bundleId: String) async throws {
        _ = try await runner.call("POST", "/wda/apps/launch", ["bundleId": .string(bundleId)], timeout: 6, countsAsMiss: false)
    }

    public func installedApps() async -> [(bundleId: String, name: String)] {
        if let appInventory { return await appInventory() }
        return []
    }

    // MARK: Hash

    static func fnv1a(_ data: Data) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}
