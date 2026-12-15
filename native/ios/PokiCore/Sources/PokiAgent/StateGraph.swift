import Foundation

// MARK: - PokiAgent · StateGraph (README rule 3: 3-stage smart backtrack, name-based blacklist)
//
// iPphone has no universal Back. When the loop lands on the wrong screen it tries, in order:
//   1. a safe left-edge drag from the vertical middle (y = 0.50) — far from the top-left
//      corner that opens Notification Center and from the bottom edge that opens Control
//      Center;
//   2. the generic close buttons only ("Kapat", "İptal", "Vazgeç", "Bitti", "Done",
//      "Close", "Cancel", "X");
//   3. bring the target app back by bundle id.
//
// The blacklist is keyed by (normalizedLabel, role, quantizedGridBucket), never by the
// Set-of-Mark number, because the numbers shift on every refresh.

public actor PokiStateGraph {
    public struct ScreenNode: Sendable, Equatable {
        public var fingerprint: String
        public var bundleID: String?
        public var topLabels: [String]
        public var visits: Int
        public var updatedAt: Date
    }

    public struct Transition: Sendable, Equatable {
        public var from: String
        public var to: String
        public var actionLine: String
        public var hits: Int
        public var failures: Int
    }

    /// Generic close labels, compared through the same normalisation the finder uses.
    public static let genericCloseLabels: Set<String> = [
        "kapat", "iptal", "vazgec", "bitti", "done", "close", "cancel", "x",
        "hayir", "no", "tamam", "ok", "geri", "back", "skip", "atla", "later", "sonra"
    ]
    /// The three stages of README rule 3.
    public static let stageEdgeDrag = 0
    public static let stageCloseButton = 1
    public static let stageRelaunch = 2

    private var blacklist: Set<String> = []
    private var nodes: [String: ScreenNode] = [:]
    private var edges: [String: Transition] = [:]
    private var stage: Int = 0
    private var wrongScreenVisits: Int = 0
    private var lastFingerprint: String = ""
    /// The stage's last action did not change the screen: move to the next stage.
    private var stageStalled = false

    public init() {}

    // MARK: Blacklist

    public func markFailed(_ element: PokiElement) {
        blacklist.insert(element.stableKey)
    }

    public func markFailed(stableKey: String) {
        blacklist.insert(stableKey)
    }

    public func isBlacklisted(_ element: PokiElement) -> Bool {
        blacklist.contains(element.stableKey)
    }

    public var blacklistedKeys: Set<String> { blacklist }

    /// Kept for the whole task; only a new task clears it (README 3c).
    public func clearForNewTask() {
        blacklist.removeAll()
        stage = 0
        wrongScreenVisits = 0
        stageStalled = false
    }

    // MARK: Graph memory (what worked from where)

    public static func fingerprint(of snapshot: PokiSnapshot) -> String {
        var keys: [String] = []
        for e in snapshot.elements.prefix(60) {
            let label = PokiTextNormalizer.normalize(e.label.isEmpty ? (e.value ?? "") : e.label)
            guard !label.isEmpty else { continue }
            keys.append("\(e.role)|\(label)")
        }
        keys.sort()
        return "\(snapshot.bundleID ?? "-")|\(keys.prefix(50).joined(separator: "|"))"
    }

    public func record(snapshot: PokiSnapshot, actionLine: String, movedOn: Bool) {
        let fp = Self.fingerprint(of: snapshot)
        let next = snapshot.bundleID ?? "-"
        let edgeKey = "\(fp)->\(actionLine)"
        var edge = edges[edgeKey] ?? Transition(from: fp, to: next, actionLine: actionLine, hits: 0, failures: 0)
        if movedOn { edge.hits += 1 } else { edge.failures += 1 }
        edges[edgeKey] = edge
        var node = nodes[fp] ?? ScreenNode(fingerprint: fp, bundleID: snapshot.bundleID,
                                           topLabels: snapshot.elements.prefix(8).map(\.label),
                                           visits: 0, updatedAt: Date())
        node.visits += 1
        node.updatedAt = Date()
        nodes[fp] = node
        if movedOn { stage = 0; stageStalled = false; wrongScreenVisits = 0 }
        lastFingerprint = fp
    }

    /// Actions that never moved the screen from here, so the model can be told not to retry.
    public func failedActions(from snapshot: PokiSnapshot) -> [String] {
        let fp = Self.fingerprint(of: snapshot)
        return edges.values
            .filter { $0.from == fp && $0.failures > 0 && $0.hits == 0 }
            .map(\.actionLine)
    }

    public func noteStall() {
        stageStalled = true
        wrongScreenVisits += 1
    }

    public func resetStage() {
        stage = 0
        stageStalled = false
    }

    public var currentStage: Int { stage }

    // MARK: The three stages

    /// The next backtrack move. `elements` is the current numbered map; `targetBundleId`
    /// (when known) is used by stage 3.
    public func nextBacktrackAction(
        elements: [PokiElement],
        screen: PokiSize = PokiSize(width: 402, height: 874),
        targetBundleId: String? = nil,
        targetAppQuery: String? = nil
    ) -> PokiAction {
        // A stage that ran and changed nothing: move on to the next.
        if stageStalled { stage = min(Self.stageRelaunch, stage + 1) }
        switch stage {
        case Self.stageEdgeDrag:
            return .swipe(
                from: PokiPoint(x: 0.03 * screen.width, y: 0.50 * screen.height),
                to: PokiPoint(x: 0.65 * screen.width, y: 0.50 * screen.height)
            )
        case Self.stageCloseButton:
            if let close = genericCloseButton(in: elements) {
                return .tap(elementId: close.id)
            }
            stage = Self.stageRelaunch
            return relaunch(targetBundleId: targetBundleId, targetAppQuery: targetAppQuery)
        default:
            return relaunch(targetBundleId: targetBundleId, targetAppQuery: targetAppQuery)
        }
    }

    /// The first generic close control that is not blacklisted and is actually worth
    /// tapping: a non-container role or a text that is exactly one of the close labels.
    public func genericCloseButton(in elements: [PokiElement]) -> PokiElement? {
        let candidates = elements.filter { e in
            guard !blacklist.contains(e.stableKey) else { return false }
            let norm = PokiTextNormalizer.normalize(e.label.isEmpty ? (e.value ?? "") : e.label)
            guard !norm.isEmpty else { return false }
            if !PokiRole.containers.contains(e.role) { return Self.genericCloseLabels.contains(norm) }
            // A full-screen container whose label is a close word still acts as the close.
            return Self.genericCloseLabels.contains(norm) && e.frame.area < screenAreaGuard
        }
        // Smallest one wins: an "X" in a corner, not the sheet behind it.
        return candidates.min { $0.frame.area < $1.frame.area }
    }

    private var screenAreaGuard: Double { 402 * 874 * 0.9 }

    private func relaunch(targetBundleId: String?, targetAppQuery: String?) -> PokiAction {
        if let bundleId = targetBundleId, !bundleId.isEmpty {
            return .launchApp(query: bundleId)
        }
        if let query = targetAppQuery, !query.isEmpty {
            return .launchApp(query: query)
        }
        return .waitForUser(reason: "Hedef uygulama bilinmiyor; kullanıcıya sorulmalı")
    }

    /// True when the snapshot is the target app's screen again.
    public func isBackOnTrack(_ snapshot: PokiSnapshot, targetBundleId: String?) -> Bool {
        guard let targetBundleId, !targetBundleId.isEmpty else { return true }
        guard let front = snapshot.bundleID else { return true }
        return front.caseInsensitiveCompare(targetBundleId) == .orderedSame
    }
}
