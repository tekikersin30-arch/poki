import Foundation

// MARK: - PokiAgent · PiLoop (README rules 4 and 6: one step, settle, reflect, escalate)
//
// One turn is exactly: look (numbered map) → one action from System 1 → apply it → wait
// for the screen to settle → reflect. Nothing is ever chained: the model may not tap,
// type and send in the same turn.
//
// Two stalls in a row on the same settled screen: System 1's long context is dropped,
// System 2 is asked with the one-line goal and the two moves that failed marked YASAKLI,
// and once its move works its heavy context is dropped again and System 1 is back.

public actor PokiPiLoop {
    public struct Outcome: Sendable {
        public var summary: String
        public var steps: Int
        public var usedFallback: Bool
    }

    private let driver: PokiDeviceDriver
    private let model: PokiDecisionModel
    private let reader: PokiScreenReader
    private let reflector: PokiActionReflector
    private let memory: PokiShortMemory
    private let graph: PokiStateGraph
    private let clipboard: PokiVerifiedClipboard
    private let gate: PokiApprovalGate
    private let finder: PokiAppFinder

    public var maxSteps: Int
    /// How many steps in a row on the same settled screen before System 2 is called.
    public var stallLimit: Int

    public init(
        driver: PokiDeviceDriver,
        model: PokiDecisionModel,
        maxSteps: Int = 30,
        stallLimit: Int = 2
    ) {
        self.driver = driver
        self.model = model
        self.reader = PokiScreenReader(driver: driver)
        self.reflector = PokiActionReflector()
        self.memory = PokiShortMemory()
        self.graph = PokiStateGraph()
        self.clipboard = PokiVerifiedClipboard()
        self.gate = PokiApprovalGate()
        self.finder = PokiAppFinder()
        self.maxSteps = maxSteps
        self.stallLimit = stallLimit
    }

    /// Run one task. `userApprovedWrite` is the owner's explicit "yes, write/send" (README 5).
    public func run(goal: String, userApprovedWrite: Bool = false) async throws -> Outcome {
        if userApprovedWrite {
            await gate.authorizeWrite(reason: "Kullanıcı açık onayı")
        } else {
            await gate.lockWrite()
        }
        await memory.resetEphemeral()
        await graph.clearForNewTask()

        // Inventory once, so "whatsappı aç" resolves to a bundle id on the first try.
        let apps = await driver.installedApps()
        if !apps.isEmpty { await finder.updateInventory(apps) }

        var stalls = 0
        var forbidden: [PokiAction] = []
        var usedFallback = false
        var steps = 0
        var lastFingerprint = ""

        while steps < maxSteps {
            steps += 1
            await memory.beginStep()
            let before = try await reader.look()
            if before.isLockedOrProtected {
                throw PokiAgentError.deviceLockedOrProtectedScreen
            }
            if before.isBlankOrCensored {
                // A passcode, Apple Pay or a censored screen is the owner's (README 2d).
                return Outcome(summary: "Bu ekran (şifre/ödeme) kullanıcıya devredildi.", steps: steps, usedFallback: usedFallback)
            }
            let fingerprint = await graph.fingerprintPublic(of: before)
            if fingerprint != lastFingerprint { stalls = 0; forbidden.removeAll() }
            lastFingerprint = fingerprint

            let action: PokiAction
            if stalls >= stallLimit {
                // README 4: System 2. Long context cleared; one-line goal + the failed
                // moves marked YASAKLI.
                await memory.clearForFallback()
                let fallback = try await model.decideFallback(
                    oneLineGoal: goalsFirstLine(goal),
                    forbiddenMoves: forbidden.map(\.singleLine),
                    elements: before.elements
                )
                action = fallback.action
                if let rule = fallback.learnedRule { await memory.addLearnedRule(rule) }
                usedFallback = true
                stalls = 0
            } else {
                action = try await model.decideFast(
                    goal: goal,
                    rollingNote: await memory.promptNote,
                    elements: before.elements,
                    forbidden: forbidden.map(\.singleLine)
                )
            }

            // README 5: the approval lock checks every write.
            try await gate.validate(action)

            switch action {
            case .finish(let summary):
                await gate.lockWrite()
                await memory.resetEphemeral()
                return Outcome(summary: summary, steps: steps, usedFallback: usedFallback)
            case .waitForUser(let reason):
                return Outcome(summary: reason, steps: steps, usedFallback: usedFallback)
            case .launchApp(let query):
                // A bundle id goes straight to launch; a name goes through the finder.
                if query.contains(".") {
                    try await driver.launch(bundleId: query)
                } else {
                    _ = try await finder.launchApp(named: query, driver: driver)
                }
            default:
                try await apply(action, on: before)
            }

            if case .finish = action { continue }
            if case .waitForUser = action { continue }

            // README 4: wait until the screen is still, then read it afresh.
            let after = try await reader.lookAfterMove()
            let tapped = tappedElement(of: action, in: before)
            let reflection = reflector.reflect(action: action, before: before, after: after, tappedElement: tapped)

            switch reflection.progress {
            case .needsOwner:
                return Outcome(summary: reflection.note, steps: steps, usedFallback: usedFallback)
            case .animating:
                // A loading screen is not a stall. Go round again without counting it.
                await memory.recordStep(action.singleLine, movedOn: true)
                continue
            case .moved, .launched:
                stalls = 0
                forbidden.removeAll()
                await graph.record(snapshot: after, actionLine: action.singleLine, movedOn: true)
                await memory.recordStep(reflection.note, movedOn: true)
                if let fact = PokiCriticalNote.extract(from: after.elements) {
                    await memory.rememberCritical(fact)
                }
                // System 2 solved the node: its heavy context goes, System 1 is back.
                usedFallback = false
            case .stalled:
                stalls += 1
                forbidden.append(action)
                await graph.noteStall()
                await graph.record(snapshot: after, actionLine: action.singleLine, movedOn: false)
                await memory.recordStep("\(action.singleLine) ilerlemedi", movedOn: false)
                if let tapped { await graph.markFailed(tapped) }
            }

            // A type/paste whose text did not read back is a stall too.
            switch action {
            case .pasteText(_, let text), .typeText(_, let text):
                if !reflector.textLanded(text, in: tapped, after: after) {
                    stalls += 1
                    forbidden.append(action)
                }
            default:
                break
            }
        }
        return Outcome(summary: "Maksimum adım sınırına ulaşıldı.", steps: steps, usedFallback: usedFallback)
    }

    private func tappedElement(of action: PokiAction, in snapshot: PokiSnapshot) -> PokiElement? {
        switch action {
        case .tap(let id), .doubleTap(let id), .longPress(let id, _),
             .pasteText(let id, _), .typeText(let id, _):
            return snapshot.element(id)
        default:
            return nil
        }
    }

    /// Apply exactly one action. No chaining: each case is a single gesture.
    private func apply(_ action: PokiAction, on snapshot: PokiSnapshot) async throws {
        switch action {
        case .tap(let id):
            guard let el = snapshot.element(id) else { return }
            try await driver.tap(el.safePoint)
        case .doubleTap(let id):
            guard let el = snapshot.element(id) else { return }
            try await driver.doubleTap(el.safePoint)
        case .longPress(let id, let ms):
            guard let el = snapshot.element(id) else { return }
            try await driver.longPress(el.safePoint, seconds: Double(ms) / 1000.0)
        case .pasteText(let id, let text):
            guard let el = snapshot.element(id) else { return }
            _ = try await clipboard.paste(text: text, into: el, driver: driver)
        case .typeText(let id, let text):
            guard let el = snapshot.element(id) else { return }
            try await driver.tap(el.safePoint)
            try await driver.typeText(text)
        case .swipe(let from, let to):
            try await driver.swipe(from: from, to: to)
        case .backtrack:
            // The 3-stage smart backtrack (README 3), starting where the graph is now.
            let target = await finder.lockedBundleId
            let backtrack = await graph.nextBacktrackAction(elements: snapshot.elements, targetBundleId: target)
            try await apply(backtrack, on: snapshot)
        case .launchApp, .waitForUser, .finish:
            break
        }
    }

    private func goalsFirstLine(_ goal: String) -> String {
        let line = goal.split(whereSeparator: \.isNewline).first.map(String.init) ?? goal
        return String(line.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
    }
}

public extension PokiStateGraph {
    /// Fingerprint exposed for the loop (same function as `StateGraph.fingerprint(of:)`).
    func fingerprintPublic(of snapshot: PokiSnapshot) -> String {
        var keys: [String] = []
        for e in snapshot.elements.prefix(60) {
            let label = PokiTextNormalizer.normalize(e.label.isEmpty ? (e.value ?? "") : e.label)
            guard !label.isEmpty else { continue }
            keys.append("\(e.role)|\(label)")
        }
        keys.sort()
        return "\(snapshot.bundleID ?? "-")|\(keys.prefix(50).joined(separator: "|"))"
    }
}
