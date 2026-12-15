import Foundation

// MARK: - PokiAgent · MemoryPages (README rule 6: short memory, one line at a time)
//
// No long conversation history travels with the loop. What travels is a single rolling
// line ("what the last steps did") plus the critical facts a later step needs (a code, a
// name, an amount) and the one-line rules System 2 teaches.
//
// This is NOT PokiCore's `MemoryPage`/`SkillStore` (the owner's per-app memory pages that
// outlive a task). This is the loop's short-term scratchpad and it is wiped per task.

public actor PokiShortMemory {
    /// One line: the last steps' progress. Never more than one line.
    public private(set) var rollingNote: String = ""
    /// Critical facts from earlier screens, each one line, newest last (at most 5).
    public private(set) var criticalFacts: [String] = []
    /// One-line rules learned from System 2 successes this session.
    public private(set) var learnedRules: [String] = []
    /// The steps of the current task, short, for the rolling note's "last steps".
    private var recentSteps: [String] = []
    public let maxFacts: Int
    public let maxRules: Int

    public init(maxFacts: Int = 5, maxRules: Int = 20) {
        self.maxFacts = maxFacts
        self.maxRules = maxRules
    }

    /// Before each step (README 6b): the previous step's raw action result is dropped, the
    /// note survives.
    public func beginStep() {
        // Nothing per-step is kept besides the note and the facts; this exists so the loop
        // has one place to say "a new step starts".
    }

    /// After a step: fold the action into the rolling line and keep only the last 3-5.
    public func recordStep(_ line: String, movedOn: Bool) {
        let oneLine = Self.firstLine(line)
        guard !oneLine.isEmpty else { return }
        recentSteps.append(movedOn ? oneLine : "\(oneLine) (ilerlemedi)")
        if recentSteps.count > 5 { recentSteps.removeFirst(recentSteps.count - 5) }
        let joined = recentSteps.joined(separator: " → ")
        rollingNote = String(joined.prefix(300))
    }

    /// A critical value from the screen that a later step will need.
    public func rememberCritical(_ fact: String) {
        let oneLine = Self.firstLine(fact)
        guard !oneLine.isEmpty, !criticalFacts.contains(oneLine) else { return }
        criticalFacts.append(oneLine)
        if criticalFacts.count > maxFacts { criticalFacts.removeFirst(criticalFacts.count - maxFacts) }
    }

    public func addLearnedRule(_ rule: String) {
        let oneLine = Self.firstLine(rule)
        guard !oneLine.isEmpty, !learnedRules.contains(oneLine) else { return }
        learnedRules.append(oneLine)
        if learnedRules.count > maxRules { learnedRules.removeFirst(learnedRules.count - maxRules) }
    }

    /// The note System 1 sees: the rolling line plus the critical facts, still one line.
    public var promptNote: String {
        var parts: [String] = []
        if !rollingNote.isEmpty { parts.append(rollingNote) }
        if !criticalFacts.isEmpty { parts.append("kritik: " + criticalFacts.joined(separator: "; ")) }
        return parts.joined(separator: " | ")
    }

    /// README 4b: before handing over to System 2 the long history is thrown away; only
    /// the one-line goal and the two forbidden moves go with it.
    public func clearForFallback() {
        recentSteps.removeAll()
        rollingNote = ""
    }

    /// README 6c: task done — the per-step notes go, only the reusable rules stay.
    public func resetEphemeral() {
        rollingNote = ""
        recentSteps.removeAll()
        criticalFacts.removeAll()
    }

    private static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
