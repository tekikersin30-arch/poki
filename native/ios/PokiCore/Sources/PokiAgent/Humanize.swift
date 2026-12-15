import Foundation

// MARK: - PokiAgent · Humanize (README rule 5: verified copy-paste)
//
// Typing letter by letter on a real iPhone is slow and drops characters through XCUITest,
// so pasting is the main road:
//   1. back up the owner's pasteboard;
//   2. tap the field; if no menu opens, double-tap; then long-press 0.6 s;
//   3. choose "Yapıştır / Paste"; confirm "Yapıştırmaya İzin Ver / Allow Paste" if iOS asks;
//   4. verify the text really is in the field (AX value or cropped OCR) before dropping the
//      temporary pasteboard; then put the owner's pasteboard back;
//   5. if pasting is refused (a secure field), fall back to typing letter by letter.

public struct PokiPasteResult: Sendable, Equatable {
    public var verified: Bool
    public var usedFallbackTyping: Bool
    public var pasteboardRestored: Bool
}

public actor PokiVerifiedClipboard {
    /// How many characters of the text must read back before it counts as pasted.
    public var verifyPrefixLength: Int
    /// How long to wait for the paste menu or the Allow Paste prompt.
    public var menuWait: Double
    public var alertWait: Double

    public init(verifyPrefixLength: Int = 6, menuWait: Double = 0.35, alertWait: Double = 0.4) {
        self.verifyPrefixLength = verifyPrefixLength
        self.menuWait = menuWait
        self.alertWait = alertWait
    }

    private static let pasteLabels: Set<String> = ["yapistir", "paste"]
    private static let allowLabels: Set<String> = [
        "izinver", "allowpaste", "yapistirmayaizinver", "allow", "izinverpaste", "pasteallow"
    ]

    /// One tap, then double-tap, then a 0.6 s hold until the edit menu shows "Yapıştır".
    private func openPasteMenu(on target: PokiElement, driver: PokiDeviceDriver) async throws -> PokiElement? {
        for attempt in 0..<3 {
            switch attempt {
            case 0: try await driver.tap(target.safePoint)
            case 1: try await driver.doubleTap(target.safePoint)
            default: try await driver.longPress(target.safePoint, seconds: 0.6)
            }
            try? await Task.sleep(nanoseconds: UInt64(menuWait * 1_000_000_000))
            let screen = try await driver.readScreen(timeout: 5)
            let numbered = PokiScreenNumberer.number(screen)
            if let paste = numbered.first(where: { e in
                let norm = PokiTextNormalizer.normalize(e.label.isEmpty ? (e.value ?? "") : e.label)
                return Self.pasteLabels.contains(norm)
            }) {
                return paste
            }
        }
        return nil
    }

    /// iOS's own "Yapıştırmaya İzin Ver" alert. The AX button first; when SpringBoard does
    /// not answer (the freeze the README describes) the driver taps the known alert button
    /// coordinates through HID.
    private func confirmAllowPaste(driver: PokiDeviceDriver) async -> Bool {
        if await driver.dismissAllowPasteAlert() { return true }
        try? await Task.sleep(nanoseconds: UInt64(alertWait * 1_000_000_000))
        guard let screen = try? await driver.readScreen(timeout: 5) else { return false }
        let numbered = PokiScreenNumberer.number(screen)
        let alertButton = numbered.first { e in
            let norm = PokiTextNormalizer.normalize(e.label.isEmpty ? (e.value ?? "") : e.label)
            return Self.allowLabels.contains(norm) || norm.contains("izinver") || norm.contains("allowpaste")
        }
        if let alertButton {
            try? await driver.tap(alertButton.safePoint)
            try? await Task.sleep(nanoseconds: UInt64(alertWait * 1_000_000_000))
            return true
        }
        return false
    }

    /// The field's value (AX) or the text read over the field's rectangle (OCR) starts with
    /// what we pasted.
    private func textLanded(_ text: String, in target: PokiElement, driver: PokiDeviceDriver) async -> Bool {
        let needle = String(text.prefix(verifyPrefixLength))
        let screen = try? await driver.readScreen(timeout: 5)
        guard let screen else { return false }
        let normalizedNeedle = PokiTextNormalizer.fold(needle)
        // 1) the AX value of the same field (or one inside its frame)
        for e in screen.elements where !e.fromPicture {
            let value = e.value ?? ""
            let label = e.label
            if e.frame.intersects(target.frame) || e.frame == target.frame {
                if PokiTextNormalizer.fold(value).contains(normalizedNeedle) { return true }
                if PokiTextNormalizer.fold(label).contains(normalizedNeedle) { return true }
            }
        }
        // 2) the OCR boxes inside the field's frame
        for e in screen.elements where e.fromPicture {
            guard e.frame.intersects(target.frame) else { continue }
            let joined = PokiTextNormalizer.fold((e.label) + " " + (e.value ?? ""))
            if joined.contains(normalizedNeedle) { return true }
        }
        return false
    }

    /// Paste `text` into `target`, verify, restore the owner's pasteboard, and fall back to
    /// typing when pasting cannot be verified.
    @discardableResult
    public func paste(text: String, into target: PokiElement, driver: PokiDeviceDriver) async throws -> PokiPasteResult {
        // A secure field never shows its value: go straight to typing.
        if target.isSecure {
            try await driver.tap(target.safePoint)
            try await driver.typeText(text)
            return PokiPasteResult(verified: true, usedFallbackTyping: true, pasteboardRestored: true)
        }
        let ownerBackup = try? await driver.readClipboard()
        var restored = false
        defer {
            if !restored {
                Task { [driver, ownerBackup] in try? await driver.writeClipboard(ownerBackup) }
            }
        }

        if let pasteItem = try await openPasteMenu(on: target, driver: driver) {
            try await driver.writeClipboard(text)
            try await driver.tap(pasteItem.safePoint)
            _ = await confirmAllowPaste(driver: driver)
            try? await Task.sleep(nanoseconds: 350_000_000)
            if await textLanded(text, in: target, driver: driver) {
                // Verified: now it is safe to put the owner's pasteboard back.
                try? await driver.writeClipboard(ownerBackup)
                restored = true
                return PokiPasteResult(verified: true, usedFallbackTyping: false, pasteboardRestored: true)
            }
        }

        // Pasting was refused or did not read back: type letter by letter.
        try await driver.tap(target.safePoint)
        try await driver.typeText(text)
        try? await driver.writeClipboard(ownerBackup)
        restored = true
        return PokiPasteResult(verified: false, usedFallbackTyping: true, pasteboardRestored: true)
    }
}
