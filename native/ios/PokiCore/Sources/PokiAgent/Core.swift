import Foundation
import CoreGraphics

// MARK: - PokiAgent · Core
//
// The eight modules the README describes (Core, Routines, Screen, StateGraph, Humanize,
// ActionReflector, MemoryPages, PiLoop) live in this folder. They were moved out of the
// root `Poki.swift` and renamed with a `Poki…` prefix so they cannot clash with PokiCore's
// own names (`ActionKind`, `Element`, `Humanize`, `MemoryPage`, `StateGraphStore`).
//
// Everything here is pure logic: no UIKit, no WebDriverAgent. The device side is behind
// `PokiDeviceDriver` (see PiLoop.swift) and is implemented by `PokiWDADriver`
// (see WDADriver.swift) on top of PokiCore's Runner.

public enum PokiAgentError: Error, Sendable, Equatable {
    case writeLockedWithoutUserApproval
    case appNotFound(String)
    case deviceLockedOrProtectedScreen
    case pasteVerificationFailed
    case needsOwner(reason: String)
}

/// One move. A plan is always exactly one of these: the loop never chains a tap, a type
/// and a send in the same turn (README rule 6).
public enum PokiAction: Sendable, Equatable {
    case tap(elementId: Int)
    case doubleTap(elementId: Int)
    case longPress(elementId: Int, durationMs: Int)
    case pasteText(elementId: Int, text: String)
    case typeText(elementId: Int, text: String)
    case swipe(from: CGPoint, to: CGPoint)
    case launchApp(query: String)
    case backtrack(stage: Int)
    case waitForUser(reason: String)
    case finish(summary: String)

    /// Writing into an app's chat or form. `PokiApprovalGate` keeps these locked unless the
    /// owner asked for a write.
    public var isMutatingExternalChatOrWrite: Bool {
        switch self {
        case .pasteText, .typeText: return true
        default: return false
        }
    }

    /// One line for the rolling note and for the "YASAKLI" list handed to System 2.
    public var singleLine: String {
        switch self {
        case .tap(let id): return "tap #\(id)"
        case .doubleTap(let id): return "doubleTap #\(id)"
        case .longPress(let id, let ms): return "longPress #\(id) \(ms)ms"
        case .pasteText(let id, let text): return "paste #\(id) \"\(text.prefix(24))\""
        case .typeText(let id, let text): return "type #\(id) \"\(text.prefix(24))\""
        case .swipe(let from, let to):
            return "swipe [\(Int(from.x * 100)),\(Int(from.y * 100))]->[\(Int(to.x * 100)),\(Int(to.y * 100))]"
        case .launchApp(let query): return "launch \"\(query)\""
        case .backtrack(let stage): return "backtrack stage \(stage)"
        case .waitForUser: return "waitForUser"
        case .finish(let summary): return "finish: \(summary.prefix(40))"
        }
    }
}

/// One numbered element of the Set-of-Mark map. `id` is the number printed on the
/// screenshot (1...n) and the number the model answers with.
public struct PokiElement: Sendable, Identifiable, Equatable {
    public let id: Int
    public let label: String
    public let role: String
    public let frame: CGRect
    public let safePoint: CGPoint
    public let value: String?
    /// Text that came from OCR because the AX tree had nothing for that surface
    /// (game, Canvas, WKWebView).
    public let fromPicture: Bool
    /// (normalizedLabel, role, quantizedGridBucket): survives a page refresh, unlike `id`.
    public let stableKey: String

    public init(
        id: Int,
        label: String,
        role: String,
        frame: CGRect,
        safePoint: CGPoint,
        value: String? = nil,
        fromPicture: Bool = false,
        stableKey: String
    ) {
        self.id = id
        self.label = label
        self.role = role
        self.frame = frame
        self.safePoint = safePoint
        self.value = value
        self.fromPicture = fromPicture
        self.stableKey = stableKey
    }

    public var blacklistKey: String { stableKey }

    public var isSecure: Bool {
        role == "SecureTextField" || role == "SecureTextEntry"
    }

    public var isEmpty: Bool { label.isEmpty && (value ?? "").isEmpty && role.isEmpty }
}

/// What one look at the phone produced.
public struct PokiSnapshot: Sendable {
    /// Hash of the screenshot bytes; equal hashes are the same screen.
    public var imageHash: String
    /// A loading indicator is on screen (AX ProgressView/ActivityIndicator, or the spinner
    /// classifier in Screen module).
    public var isAnimating: Bool
    public var elements: [PokiElement]
    public var foregroundBundleID: String?
    public var foregroundName: String?
    /// SpringBoard is in front and the phone is on its lock screen, or Guided Access is on.
    public var isLockedOrProtected: Bool
    /// The screenshot is black/blank/censored: a passcode, Apple Pay or a secure field.
    public var isBlankOrCensored: Bool
    public var frame: PokiFrame?

    public init(
        imageHash: String = "",
        isAnimating: Bool = false,
        elements: [PokiElement] = [],
        foregroundBundleID: String? = nil,
        foregroundName: String? = nil,
        isLockedOrProtected: Bool = false,
        isBlankOrCensored: Bool = false,
        frame: PokiFrame? = nil
    ) {
        self.imageHash = imageHash
        self.isAnimating = isAnimating
        self.elements = elements
        self.foregroundBundleID = foregroundBundleID
        self.foregroundName = foregroundName
        self.isLockedOrProtected = isLockedOrProtected
        self.isBlankOrCensored = isBlankOrCensored
        self.frame = frame
    }

    public func element(_ id: Int) -> PokiElement? { elements.first { $0.id == id } }
}

/// The Approval Lock (README rule 5). Reading, summarising and asking-the-owner tasks keep
/// every write locked; only an explicit owner approval produces the unlock token.
public actor PokiApprovalGate {
    private var writeUnlocked = false
    private var unlockReason: String?

    public init() {}

    public func authorizeWrite(reason: String) {
        writeUnlocked = true
        unlockReason = reason
    }

    public func lockWrite() {
        writeUnlocked = false
        unlockReason = nil
    }

    public var isUnlocked: Bool { writeUnlocked }

    public func validate(_ action: PokiAction) throws {
        if action.isMutatingExternalChatOrWrite && !writeUnlocked {
            throw PokiAgentError.writeLockedWithoutUserApproval
        }
    }
}
