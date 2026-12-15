import Foundation
import CoreGraphics
import CryptoKit

// MARK: - Core Module

public enum ActionKind: Sendable, Codable, Equatable {
    case tap(elementId: Int)
    case doubleTap(elementId: Int)
    case longPress(elementId: Int, durationMs: Int)
    case pasteText(elementId: Int, text: String)
    case typeText(elementId: Int, text: String)
    case swipe(from: CGPoint, to: CGPoint)
    case launchApp(query: String)
    case backtrack
    case waitForUser(reason: String)
    case finish(summary: String)

    var isMutatingExternalChatOrWrite: Bool {
        switch self {
        case .pasteText, .typeText: return true
        default: return false
        }
    }
}

public struct ScreenElement: Sendable, Identifiable, Equatable {
    public let id: Int
    public let label: String
    public let role: String
    public let frame: CGRect
    public let safePoint: CGPoint
    public let value: String?

    public var blacklistKey: String {
        let normLabel = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let gx = Int((frame.midX * 10).rounded())
        let gy = Int((frame.midY * 10).rounded())
        return "\(normLabel)|\(role)|\(gx)x\(gy)"
    }
}

public actor ApprovalGate {
    private var writeUnlocked = false
    private var unlockReason: String?

    public func authorizeWrite(reason: String) {
        writeUnlocked = true
        unlockReason = reason
    }

    public func lockWrite() {
        writeUnlocked = false
        unlockReason = nil
    }

    public func validate(_ action: ActionKind) throws {
        if action.isMutatingExternalChatOrWrite && !writeUnlocked {
            throw AgentError.writeLockedWithoutUserApproval
        }
    }
}

public enum AgentError: Error, Sendable {
    case writeLockedWithoutUserApproval
    case appNotFound(String)
    case deviceLockedOrProtectedScreen
    case pasteVerificationFailed
}

// MARK: - Routines Module (Universal App Finder)

public struct AppEntry: Sendable, Codable {
    public let bundleId: String
    public let displayName: String
    public let normalizedName: String
}

public actor UniversalAppFinder {
    private var installedApps: [AppEntry] = []
    private var learnedCache: [String: String] = [:]

    public func updateInventory(_ rawApps: [(bundleId: String, name: String)]) {
        self.installedApps = rawApps.map {
            AppEntry(bundleId: $0.bundleId, displayName: $0.name, normalizedName: Self.normalize($0.name))
        }
    }

    public func resolveBundleId(for rawQuery: String) -> String? {
        let norm = Self.normalize(rawQuery)
        if let cached = learnedCache[norm] { return cached }
        if let exact = installedApps.first(where: { $0.normalizedName == norm }) {
            learnedCache[norm] = exact.bundleId
            return exact.bundleId
        }

        var best: (bundleId: String, score: Double)?
        for app in installedApps {
            let jw = Self.jaroWinkler(norm, app.normalizedName)
            let dl = Self.normalizedDamerauLevenshtein(norm, app.normalizedName)
            let score = (jw * 0.6) + (dl * 0.4)
            if score >= 0.82 && (best == nil || score > best!.score) {
                best = (app.bundleId, score)
            }
        }
        if let hit = best {
            learnedCache[norm] = hit.bundleId
            return hit.bundleId
        }
        return nil
    }

    public static func normalize(_ input: String) -> String {
        let folded = input
            .lowercased(with: Locale(identifier: "tr_TR"))
            .replacingOccurrences(of: "ı", with: "i")
            .replacingOccurrences(of: "ğ", with: "g")
            .replacingOccurrences(of: "ü", with: "u")
            .replacingOccurrences(of: "ş", with: "s")
            .replacingOccurrences(of: "ö", with: "o")
            .replacingOccurrences(of: "ç", with: "c")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .joined()
        let suffixes = ["dan", "den", "tan", "ten", "nda", "nde", "yi", "yu", "ya", "ye", "da", "de", "ta", "te", "i", "e", "a"]
        for s in suffixes where folded.count > s.count + 3 && folded.hasSuffix(s) {
            return String(folded.dropLast(s.count))
        }
        return folded
    }

    private static func jaroWinkler(_ s1: String, _ s2: String) -> Double {
        let a = Array(s1), b = Array(s2)
        if a.isEmpty || b.isEmpty { return a.isEmpty && b.isEmpty ? 1.0 : 0.0 }
        let matchDist = max(0, max(a.count, b.count) / 2 - 1)
        var aMatches = Array(repeating: false, count: a.count)
        var bMatches = Array(repeating: false, count: b.count)
        var matches = 0.0
        for i in 0..<a.count {
            let start = max(0, i - matchDist), end = min(i + matchDist + 1, b.count)
            if start >= end { continue }
            for j in start..<end where !bMatches[j] && a[i] == b[j] {
                aMatches[i] = true; bMatches[j] = true; matches += 1; break
            }
        }
        if matches == 0 { return 0.0 }
        var t = 0.0, k = 0
        for i in 0..<a.count where aMatches[i] {
            while !bMatches[k] { k += 1 }
            if a[i] != b[k] { t += 1 }
            k += 1
        }
        let jaro = (matches / Double(a.count) + matches / Double(b.count) + (matches - t / 2.0) / matches) / 3.0
        var prefix = 0
        for i in 0..<min(4, min(a.count, b.count)) where a[i] == b[i] { prefix += 1 }
        return jaro + Double(prefix) * 0.1 * (1.0 - jaro)
    }

    private static func normalizedDamerauLevenshtein(_ s1: String, _ s2: String) -> Double {
        let a = Array(s1), b = Array(s2)
        let m = a.count, n = b.count
        if m == 0 || n == 0 { return m == n ? 1.0 : 0.0 }
        var d = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        for i in 0...m { d[i][0] = i }
        for j in 0...n { d[0][j] = j }
        for i in 1...m {
            for j in 1...n {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
                if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] {
                    d[i][j] = min(d[i][j], d[i - 2][j - 2] + cost)
                }
            }
        }
        return 1.0 - Double(d[m][n]) / Double(max(m, n))
    }
}

// MARK: - Screen Module

public enum SafeInnerPointCalculator {
    public static func compute(for target: CGRect, neighbors: [CGRect]) -> CGPoint {
        let insetX = min(target.width * 0.15, 0.02)
        let insetY = min(target.height * 0.15, 0.015)
        let safeRect = target.insetBy(dx: insetX, dy: insetY)
        let activeRect = safeRect.isNull ? target : safeRect

        var bestPoint = CGPoint(x: activeRect.midX, y: activeRect.midY)
        var bestClearance = -1.0

        for ix in 0...4 {
            for iy in 0...4 {
                let px = activeRect.minX + activeRect.width * (CGFloat(ix) / 4.0)
                let py = activeRect.minY + activeRect.height * (CGFloat(iy) / 4.0)
                if py < 0.065 || py > 0.96 { continue }
                let candidate = CGPoint(x: px, y: py)

                var minDist = Double.greatestFiniteMagnitude
                for n in neighbors where n != target {
                    let dx = max(n.minX - candidate.x, 0, candidate.x - n.maxX)
                    let dy = max(n.minY - candidate.y, 0, candidate.y - n.maxY)
                    minDist = min(minDist, hypot(Double(dx), Double(dy)))
                }
                if minDist > bestClearance {
                    bestClearance = minDist
                    bestPoint = candidate
                }
            }
        }
        return bestPoint
    }
}

// MARK: - StateGraph Module

public actor StateGraphBacktracker {
    private var blacklist: Set<String> = []
    private let genericCloseLabels: Set<String> = ["kapat", "iptal", "vazgec", "bitti", "done", "close", "cancel", "x"]

    public func markFailed(_ element: ScreenElement) {
        blacklist.insert(element.blacklistKey)
    }

    public func isBlacklisted(_ element: ScreenElement) -> Bool {
        blacklist.contains(element.blacklistKey)
    }

    public func clearForNewTask() {
        blacklist.removeAll()
    }

    public func nextBacktrackAction(stage: Int, elements: [ScreenElement], targetAppQuery: String) -> ActionKind {
        switch stage {
        case 0:
            return .swipe(from: CGPoint(x: 0.03, y: 0.50), to: CGPoint(x: 0.65, y: 0.50))
        case 1:
            if let closeBtn = elements.first(where: {
                !blacklist.contains($0.blacklistKey) &&
                genericCloseLabels.contains(UniversalAppFinder.normalize($0.label))
            }) {
                return .tap(elementId: closeBtn.id)
            }
            return .launchApp(query: targetAppQuery)
        default:
            return .launchApp(query: targetAppQuery)
        }
    }
}

// MARK: - Humanize Module

public protocol DeviceDriver: Sendable {
    func tap(normalizedPoint: CGPoint) async throws
    func doubleTap(normalizedPoint: CGPoint) async throws
    func longPress(normalizedPoint: CGPoint, durationMs: Int) async throws
    func swipe(from: CGPoint, to: CGPoint) async throws
    func typeText(_ text: String) async throws
    func readClipboard() async throws -> String?
    func writeClipboard(_ text: String?) async throws
    func tryDismissAllowPasteAlert() async -> Bool
    func captureScreenAndElements() async throws -> (imageHash: String, isAnimating: Bool, elements: [ScreenElement])
    func launch(bundleId: String) async throws
}

public actor VerifiedClipboardManager {
    private let driver: DeviceDriver
    public init(driver: DeviceDriver) { self.driver = driver }

    public func pasteWithVerification(target: ScreenElement, text: String) async throws {
        let userBackup = try await driver.readClipboard()
        defer {
            Task { try? await driver.writeClipboard(userBackup) }
        }

        var pasteMenuElement: ScreenElement?
        for attempt in 0..<3 {
            switch attempt {
            case 0: try await driver.tap(normalizedPoint: target.safePoint)
            case 1: try await driver.doubleTap(normalizedPoint: target.safePoint)
            default: try await driver.longPress(normalizedPoint: target.safePoint, durationMs: 600)
            }
            try await Task.sleep(for: .milliseconds(350))
            let (_, _, elements) = try await driver.captureScreenAndElements()
            if let pasteBtn = elements.first(where: {
                let n = UniversalAppFinder.normalize($0.label)
                return n == "yapistir" || n == "paste"
            }) {
                pasteMenuElement = pasteBtn
                break
            }
        }

        if let pasteBtn = pasteMenuElement {
            try await driver.writeClipboard(text)
            try await driver.tap(normalizedPoint: pasteBtn.safePoint)
            _ = await driver.tryDismissAllowPasteAlert()
            try await Task.sleep(for: .milliseconds(300))

            let (_, _, postElements) = try await driver.captureScreenAndElements()
            let verified = postElements.contains {
                $0.frame.intersects(target.frame) && ($0.value?.contains(String(text.prefix(6))) ?? false)
            }
            if verified { return }
        }

        try await driver.tap(normalizedPoint: target.safePoint)
        try await driver.typeText(text)
    }
}

// MARK: - MemoryPages & PiLoop Orchestrator

public actor MemoryPages {
    public private(set) var rollingNote: String = ""
    public private(set) var learnedOneLineRules: [String] = []

    public func updateNote(_ note: String) {
        rollingNote = note.components(separatedBy: .newlines).first ?? note
    }

    public func addLearnedRule(_ rule: String) {
        let singleLine = rule.components(separatedBy: .newlines).first ?? rule
        if !singleLine.isEmpty { learnedOneLineRules.append(singleLine) }
    }

    public func resetEphemeral() {
        rollingNote = ""
    }
}

public protocol LLMClient: Sendable {
    func decideNextActionFast(goal: String, rollingNote: String, elements: [ScreenElement], forbidden: [String]) async throws -> ActionKind
    func decideNextActionFallback(oneLineGoal: String, forbiddenMoves: [String], elements: [ScreenElement]) async throws -> (action: ActionKind, learnedRule: String?)
}

public actor PiLoop {
    private let driver: DeviceDriver
    private let llm: LLMClient
    private let gate = ApprovalGate()
    private let memory = MemoryPages()
    private let backtracker = StateGraphBacktracker()
    private let clipboard: VerifiedClipboardManager

    public init(driver: DeviceDriver, llm: LLMClient) {
        self.driver = driver
        self.llm = llm
        self.clipboard = VerifiedClipboardManager(driver: driver)
    }

    public func run(goal: String, userApprovedWrite: Bool = false) async throws -> String {
        if userApprovedWrite { await gate.authorizeWrite(reason: "Kullanıcı açık onayı") }
        else { await gate.lockWrite() }

        await memory.resetEphemeral()
        await backtracker.clearForNewTask()

        var consecutiveStalls = 0
        var lastHash = ""
        var forbiddenMoves: [String] = []

        for _ in 0..<25 {
            var snapshot = try await driver.captureScreenAndElements()
            var waitCount = 0
            while snapshot.isAnimating && waitCount < 8 {
                try await Task.sleep(for: .milliseconds(300))
                snapshot = try await driver.captureScreenAndElements()
                waitCount += 1
            }

            let usableElements = snapshot.elements.filter { !($0.label.isEmpty && $0.role.isEmpty) }
            let action: ActionKind

            if consecutiveStalls >= 2 {
                let fallback = try await llm.decideNextActionFallback(
                    oneLineGoal: goal,
                    forbiddenMoves: forbiddenMoves,
                    elements: usableElements
                )
                action = fallback.action
                if let rule = fallback.learnedRule { await memory.addLearnedRule(rule) }
                consecutiveStalls = 0
                forbiddenMoves.removeAll()
            } else {
                let note = await memory.rollingNote
                action = try await llm.decideNextActionFast(
                    goal: goal,
                    rollingNote: note,
                    elements: usableElements,
                    forbidden: forbiddenMoves
                )
            }

            try await gate.validate(action)

            switch action {
            case .tap(let id):
                if let el = usableElements.first(where: { $0.id == id }) {
                    try await driver.tap(normalizedPoint: el.safePoint)
                }
            case .pasteText(let id, let text):
                if let el = usableElements.first(where: { $0.id == id }) {
                    try await clipboard.pasteWithVerification(target: el, text: text)
                }
            case .typeText(let id, let text):
                if let el = usableElements.first(where: { $0.id == id }) {
                    try await driver.tap(normalizedPoint: el.safePoint)
                    try await driver.typeText(text)
                }
            case .swipe(let from, let to):
                try await driver.swipe(from: from, to: to)
            case .finish(let summary):
                await gate.lockWrite()
                return summary
            case .waitForUser(let reason):
                return reason
            default:
                break
            }

            try await Task.sleep(for: .milliseconds(350))
            let after = try await driver.captureScreenAndElements()
            if after.imageHash == lastHash || after.imageHash == snapshot.imageHash {
                consecutiveStalls += 1
                forbiddenMoves.append("\(action)")
                if case .tap(let id) = action, let el = usableElements.first(where: { $0.id == id }) {
                    await backtracker.markFailed(el)
                }
            } else {
                consecutiveStalls = 0
                forbiddenMoves.removeAll()
                await memory.updateNote("Son hamle ekranı ilerletti: \(action)")
            }
            lastHash = after.imageHash
        }
        return "Maksimum adım sınırına ulaşıldı."
    }
}
