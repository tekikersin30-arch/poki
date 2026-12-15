import Foundation

// MARK: - PokiAgent · Core
//
// The eight modules the README describes (Core, Routines, Screen, StateGraph, Humanize,
// ActionReflector, MemoryPages, PiLoop) live in this folder. They were moved out of the
// root `Poki.swift` and renamed with a `Poki…` prefix so they cannot clash with PokiCore's
// own names (`ActionKind`, `Element`, `Humanize`, `MemoryPage`, `StateGraphStore`).
//
// Everything here is pure logic: no UIKit, no CoreGraphics, no WebDriverAgent, so the
// package still builds and tests on Linux. The device side is behind `PokiDeviceDriver`
// (below) and is implemented by `PokiWDADriver` (WDADriver.swift) on top of PokiCore's
// `Runner`; the LLM side is behind `PokiDecisionModel`.

public struct PokiPoint: Sendable, Equatable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

public struct PokiRect: Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    public var centre: PokiPoint { PokiPoint(x: x + width / 2, y: y + height / 2) }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var area: Double { max(0, width) * max(0, height) }
    public var isEmpty: Bool { width <= 0 || height <= 0 }
    public func contains(_ p: PokiPoint) -> Bool { x <= p.x && p.x <= maxX && y <= p.y && p.y <= maxY }
    public func intersects(_ o: PokiRect) -> Bool {
        let left = max(x, o.x), top = max(y, o.y), right = min(maxX, o.maxX), bottom = min(maxY, o.maxY)
        return right > left && bottom > top
    }
    public func insetBy(dx: Double, dy: Double) -> PokiRect {
        PokiRect(x: x + dx, y: y + dy, width: width - 2 * dx, height: height - 2 * dy)
    }
}

public struct PokiSize: Sendable, Equatable {
    public var width: Double
    public var height: Double
    public init(width: Double, height: Double) { self.width = width; self.height = height }
}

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
    case swipe(from: PokiPoint, to: PokiPoint)
    case launchApp(query: String)
    case backtrack(stage: Int)
    case waitForUser(reason: String)
    case finish(summary: String)

    /// Writing into an app's chat or form. `PokiApprovalGate` keeps these locked unless the
    /// owner asked for a write (README rule 5).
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
    public let frame: PokiRect
    public let safePoint: PokiPoint
    public let value: String?
    /// Text that came from OCR because the AX tree had nothing for that surface.
    public let fromPicture: Bool
    public let stableKey: String

    public init(id: Int, label: String, role: String, frame: PokiRect, safePoint: PokiPoint,
                value: String? = nil, fromPicture: Bool = false, stableKey: String) {
        self.id = id; self.label = label; self.role = role; self.frame = frame
        self.safePoint = safePoint; self.value = value; self.fromPicture = fromPicture
        self.stableKey = stableKey
    }

    public var blacklistKey: String { stableKey }
    public var isSecure: Bool { role == "SecureTextField" || role == "SecureTextEntry" }
}

/// An element as a driver reports it, before numbering.
public struct PokiRawElement: Sendable, Equatable {
    public var label: String
    public var role: String
    public var value: String?
    public var frame: PokiRect
    public var fromPicture: Bool
    public init(label: String, role: String, value: String? = nil, frame: PokiRect, fromPicture: Bool = false) {
        self.label = label; self.role = role; self.value = value
        self.frame = frame; self.fromPicture = fromPicture
    }
}

/// A coarse grayscale grid of the screenshot, so two frames can be compared without
/// ImageIO. The settle detector masks the status bar and the bottom indicator from it.
public struct PokiFrame: Sendable, Equatable {
    public var columns: Int
    public var rows: Int
    public var cells: [UInt8]

    public init(columns: Int, rows: Int, cells: [UInt8]) {
        self.columns = columns; self.rows = rows; self.cells = cells
    }

    /// Fraction (0...1) of the unmasked cells whose brightness changed by more than `threshold`.
    /// The status bar (top 7 %), the home-indicator area (bottom 4 %) and a blinking caret
    /// (a handful of cells) do not count.
    public func difference(from other: PokiFrame, threshold: Int = 12) -> Double {
        guard columns == other.columns, rows == other.rows, cells.count == other.cells.count, rows > 0 else {
            return 1
        }
        var counted = 0, changed = 0
        for r in 0..<rows {
            let frac = Double(r) / Double(rows)
            if frac < 0.07 || frac > 0.96 { continue }
            for c in 0..<columns {
                let i = r * columns + c
                counted += 1
                if abs(Int(cells[i]) - Int(other.cells[i])) > threshold { changed += 1 }
            }
        }
        return counted == 0 ? 0 : Double(changed) / Double(counted)
    }
}

/// One look at the phone, numbered and ready for the model.
public struct PokiSnapshot: Sendable {
    public var imageHash: String
    public var isAnimating: Bool
    public var elements: [PokiElement]
    public var bundleID: String?
    public var appName: String?
    public var isLockedOrProtected: Bool
    public var isBlankOrCensored: Bool
    public var frame: PokiFrame?

    public init(imageHash: String = "", isAnimating: Bool = false, elements: [PokiElement] = [],
                bundleID: String? = nil, appName: String? = nil, isLockedOrProtected: Bool = false,
                isBlankOrCensored: Bool = false, frame: PokiFrame? = nil) {
        self.imageHash = imageHash; self.isAnimating = isAnimating; self.elements = elements
        self.bundleID = bundleID; self.appName = appName
        self.isLockedOrProtected = isLockedOrProtected
        self.isBlankOrCensored = isBlankOrCensored; self.frame = frame
    }

    public func element(_ id: Int) -> PokiElement? { elements.first { $0.id == id } }
}

/// What a driver returns before the Screen module numbers it.
public struct PokiRawScreen: Sendable {
    public var elements: [PokiRawElement]
    public var imageHash: String
    public var isAnimating: Bool
    public var bundleID: String?
    public var appName: String?
    public var isLockedOrProtected: Bool
    public var isBlankOrCensored: Bool
    public var frame: PokiFrame?
    public var screenSize: PokiSize

    public init(elements: [PokiRawElement] = [], imageHash: String = "", isAnimating: Bool = false,
                bundleID: String? = nil, appName: String? = nil, isLockedOrProtected: Bool = false,
                isBlankOrCensored: Bool = false, frame: PokiFrame? = nil,
                screenSize: PokiSize = PokiSize(width: 402, height: 874)) {
        self.elements = elements; self.imageHash = imageHash; self.isAnimating = isAnimating
        self.bundleID = bundleID; self.appName = appName
        self.isLockedOrProtected = isLockedOrProtected
        self.isBlankOrCensored = isBlankOrCensored; self.frame = frame; self.screenSize = screenSize
    }
}

/// The device side (README section 3): WDA/XCUITest, iPhone Mirroring, an HID bridge, or a
/// fake in tests.
public protocol PokiDeviceDriver: Sendable {
    func readScreen(timeout: Double) async throws -> PokiRawScreen
    func tap(_ point: PokiPoint) async throws
    func doubleTap(_ point: PokiPoint) async throws
    func longPress(_ point: PokiPoint, seconds: Double) async throws
    func swipe(from: PokiPoint, to: PokiPoint) async throws
    func typeText(_ text: String) async throws
    /// nil when the driver cannot read the pasteboard.
    func readClipboard() async throws -> String?
    func writeClipboard(_ text: String?) async throws
    /// Taps "İzin Ver" / "Allow Paste" on iOS's paste prompt; true when it went away.
    func dismissAllowPasteAlert() async -> Bool
    func launch(bundleId: String) async throws
    /// (bundleId, displayName) of the apps on the phone; empty when the driver cannot list them.
    func installedApps() async -> [(bundleId: String, name: String)]
}

/// The LLM side: a fast System 1 and a strong System 2 (README rule 4).
public protocol PokiDecisionModel: Sendable {
    func decideFast(goal: String, rollingNote: String, elements: [PokiElement],
                    forbidden: [String]) async throws -> PokiAction
    func decideFallback(oneLineGoal: String, forbiddenMoves: [String],
                        elements: [PokiElement]) async throws -> PokiDecision
}

public struct PokiDecision: Sendable {
    public var action: PokiAction
    public var learnedRule: String?
    public init(action: PokiAction, learnedRule: String? = nil) {
        self.action = action; self.learnedRule = learnedRule
    }
}

/// The Approval Lock (README rule 5). Reading, summarising and asking-the-owner tasks keep
/// every write locked; only an explicit owner approval produces the unlock.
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
