import Foundation

// MARK: - PokiAgent · Routines (README rule 1: Universal App Finder + Direct Launcher)
//
// The owner says "whatsappı aç" / "Instagaram" / "youtube'a git". The finder cleans the
// Turkish suffixes, folds the accents, scores every installed app with Jaro-Winkler and
// Damerau-Levenshtein (>= 0.82) and opens the winner by bundle id, without ever going
// through the home screen or Spotlight.

public struct PokiAppEntry: Sendable, Equatable {
    public let bundleId: String
    public let displayName: String
    public let normalizedName: String

    public init(bundleId: String, displayName: String) {
        self.bundleId = bundleId
        self.displayName = displayName
        self.normalizedName = PokiTextNormalizer.normalize(displayName)
    }
}

/// Turkish-aware normalisation shared by the finder, the backtracker's close-button
/// lookup and the clipboard menu lookup ("Yapıştır" -> "yapistir").
public enum PokiTextNormalizer {
    private static let suffixes: [String] = [
        "lardan", "lerden", "dan", "den", "tan", "ten", "nda", "nde", "yi", "yu",
        "ya", "ye", "da", "de", "ta", "te", "i", "u", "e", "a"
    ]

    public static func fold(_ input: String) -> String {
        var s = input.lowercased(with: Locale(identifier: "tr_TR"))
        let table: [(String, String)] = [
            ("ı", "i"), ("ş", "s"), ("ğ", "g"), ("ü", "u"), ("ö", "o"), ("ç", "c"),
            ("â", "a"), ("î", "i"), ("û", "u")
        ]
        for (from, to) in table { s = s.replacingOccurrences(of: from, with: to) }
        // Decomposed (NFD) input: strip combining marks too.
        s = s.decomposedStringWithCanonicalMapping
            .filter { !$0.unicodeScalars.allSatisfy { $0.properties.isDiacritic } }
        return s
    }

    /// Lowercase, accent-folded, punctuation and spaces removed, Turkish suffix dropped.
    public static func normalize(_ input: String) -> String {
        let folded = fold(input).components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
        guard !folded.isEmpty else { return "" }
        for s in suffixes where folded.count > s.count + 3 && folded.hasSuffix(s) {
            return String(folded.dropLast(s.count))
        }
        return folded
    }

    public static func jaroWinkler(_ s1: String, _ s2: String) -> Double {
        let a = Array(s1), b = Array(s2)
        if a.isEmpty || b.isEmpty { return a.isEmpty && b.isEmpty ? 1.0 : 0.0 }
        let matchDist = max(0, max(a.count, b.count) / 2 - 1)
        var aMatches = Array(repeating: false, count: a.count)
        var bMatches = Array(repeating: false, count: b.count)
        var matches = 0.0
        for i in 0..<a.count {
            let start = max(0, i - matchDist)
            let end = min(i + matchDist + 1, b.count)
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

    /// 1.0 for equal strings, 0.0 for wholly different ones; counts a transposition as one edit.
    public static func normalizedDamerauLevenshtein(_ s1: String, _ s2: String) -> Double {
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

    /// Jaro-Winkler (60 %) + Damerau-Levenshtein (40 %).
    public static func similarity(_ s1: String, _ s2: String) -> Double {
        jaroWinkler(s1, s2) * 0.6 + normalizedDamerauLevenshtein(s1, s2) * 0.4
    }
}

public actor PokiAppFinder {
    public static let threshold = 0.82

    private var installedApps: [PokiAppEntry] = []
    /// Learned matches: normalized query -> bundleId. Kept for the life of the agent.
    private var learnedCache: [String: String] = [:]
    /// Left over from a failed launch attempt; cleared before a new intent (README 1b).
    private var searchCandidates: [(bundleId: String, score: Double)] = []
    /// Raw query buffer; dropped once the app is in front (README 1c).
    private var queryBuffer: String = ""
    /// The app our last launch brought to the front; nil until the launcher sets it.
    private var activeBundleLock: String?

    public init() {}

    public func updateInventory(_ apps: [(bundleId: String, name: String)]) {
        installedApps = apps
            .filter { !$0.bundleId.isEmpty }
            .map { PokiAppEntry(bundleId: $0.bundleId, displayName: $0.name) }
            .filter { !$0.normalizedName.isEmpty }
    }

    public var inventoryCount: Int { installedApps.count }

    /// README 1b: before a new launch intent, forget the previous attempt's candidates and
    /// the old active-app lock.
    public func beginLaunchIntent() {
        searchCandidates.removeAll()
        activeBundleLock = nil
        queryBuffer = ""
    }

    /// README 1c: after the app is in front, drop the raw query and the scoring array; keep
    /// only the confirmed match in the cache.
    public func finishLaunchIntent(confirmedBundleId: String?, for rawQuery: String) {
        if let confirmedBundleId {
            let key = PokiTextNormalizer.normalize(rawQuery)
            if !key.isEmpty { learnedCache[key] = confirmedBundleId }
            activeBundleLock = confirmedBundleId
        }
        searchCandidates.removeAll()
        queryBuffer = ""
    }

    public func remember(bundleId: String, for rawQuery: String) {
        let key = PokiTextNormalizer.normalize(rawQuery)
        guard !key.isEmpty else { return }
        learnedCache[key] = bundleId
    }

    /// Resolves a spoken or typed name to a bundle id. nil when nothing is close enough.
    public func resolveBundleId(for rawQuery: String) -> String? {
        let norm = PokiTextNormalizer.normalize(rawQuery)
        guard !norm.isEmpty else { return nil }
        queryBuffer = rawQuery
        if let cached = learnedCache[norm], installedApps.contains(where: { $0.bundleId == cached }) {
            return cached
        }
        if let exact = installedApps.first(where: { $0.normalizedName == norm }) {
            return exact.bundleId
        }
        // Also accept a bundle id tail ("whatsapp" for net.whatsapp.WhatsApp).
        if let byId = installedApps.first(where: {
            let tail = $0.bundleId.split(separator: ".").last.map(String.init) ?? $0.bundleId
            return PokiTextNormalizer.normalize(String(tail)) == norm
                || $0.bundleId.lowercased() == rawQuery.lowercased()
        }) {
            return byId.bundleId
        }
        var scored: [(bundleId: String, score: Double)] = []
        for app in installedApps {
            let score = PokiTextNormalizer.similarity(norm, app.normalizedName)
            scored.append((app.bundleId, score))
        }
        searchCandidates = scored.filter { $0.score >= 0.5 }.sorted { $0.score > $1.score }
        if let hit = searchCandidates.first, hit.score >= Self.threshold {
            return hit.bundleId
        }
        return nil
    }

    /// The close scores, for a message to the owner ("did you mean …?").
    public func suggestions(for rawQuery: String, limit: Int = 3) -> [String] {
        let norm = PokiTextNormalizer.normalize(rawQuery)
        guard !norm.isEmpty else { return [] }
        return installedApps
            .map { (name: $0.displayName, score: PokiTextNormalizer.similarity(norm, $0.normalizedName)) }
            .sorted { $0.score > $1.score }
            .prefix(limit)
            .map(\.name)
    }

    /// README 1: opens the app by bundle id, never via the home screen or Spotlight.
    @discardableResult
    public func launchApp(named rawQuery: String, driver: PokiDeviceDriver) async throws -> String {
        beginLaunchIntent()
        guard let bundleId = resolveBundleId(for: rawQuery) else {
            searchCandidates.removeAll()
            queryBuffer = ""
            throw PokiAgentError.appNotFound(rawQuery)
        }
        let before = try await driver.readScreen(timeout: 6)
        // Locked screen (SpringBoard in front) or Guided Access: do not loop on it.
        if before.isLockedOrProtected {
            queryBuffer = ""
            throw PokiAgentError.deviceLockedOrProtectedScreen
        }
        try await driver.launch(bundleId: bundleId)
        let after = try await driver.readScreen(timeout: 6)
        if after.isLockedOrProtected {
            queryBuffer = ""
            throw PokiAgentError.deviceLockedOrProtectedScreen
        }
        if let front = after.bundleID, front.caseInsensitiveCompare(bundleId) == .orderedSame {
            finishLaunchIntent(confirmedBundleId: bundleId, for: rawQuery)
        } else {
            // The launch was sent; the app may still be coming up. Keep the match, drop the
            // raw buffer.
            queryBuffer = ""
        }
        return bundleId
    }

    /// Which app is front, for the loop's "is the target app still in front?" check.
    public var lockedBundleId: String? { activeBundleLock }

    /// True when the finder can open the query without asking the owner anything.
    public func canResolve(_ rawQuery: String) -> Bool {
        resolveBundleId(for: rawQuery) != nil
    }
}
