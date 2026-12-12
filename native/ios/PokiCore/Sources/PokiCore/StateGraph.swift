import Foundation
import PokiCore

/// Uygulama içi ekranları düğüm (Node), geçiş eylemlerini kenar (Edge) olarak tutan TAG-Nav durum grafiği.
final class StateGraphStore: @unchecked Sendable {
    struct StateNode: Codable, Sendable {
        let id: String
        let bundleID: String
        var topLabels: [String]
        var updatedAt: Date
    }

    struct StateEdge: Codable, Sendable {
        let fromID: String
        let toID: String
        let bundleID: String
        var actionJSON: String
        var anchorLabel: String?
        var anchorIdentifier: String?
        var anchorType: String?
        var hits: Int
        var failures: Int
        var updatedAt: Date

        init(fromID: String, toID: String, bundleID: String, actionJSON: String,
             anchorLabel: String?, anchorIdentifier: String?, anchorType: String?,
             hits: Int, failures: Int = 0, updatedAt: Date) {
            self.fromID = fromID
            self.toID = toID
            self.bundleID = bundleID
            self.actionJSON = actionJSON
            self.anchorLabel = anchorLabel
            self.anchorIdentifier = anchorIdentifier
            self.anchorType = anchorType
            self.hits = hits
            self.failures = failures
            self.updatedAt = updatedAt
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            fromID = try c.decode(String.self, forKey: .fromID)
            toID = try c.decode(String.self, forKey: .toID)
            bundleID = try c.decode(String.self, forKey: .bundleID)
            actionJSON = try c.decode(String.self, forKey: .actionJSON)
            anchorLabel = try c.decodeIfPresent(String.self, forKey: .anchorLabel)
            anchorIdentifier = try c.decodeIfPresent(String.self, forKey: .anchorIdentifier)
            anchorType = try c.decodeIfPresent(String.self, forKey: .anchorType)
            hits = try c.decode(Int.self, forKey: .hits)
            failures = try c.decodeIfPresent(Int.self, forKey: .failures) ?? 0
            updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        }
    }

    private struct GraphDisk: Codable {
        var nodes: [String: StateNode] = [:]
        var edges: [StateEdge] = []
    }

    private static let fingerprintTypes: Set<String> = [
        "Button", "TextField", "SecureTextField", "SearchField", "Switch",
        "Slider", "SegmentedControl", "Tab", "Link", "Cell",
        "CollectionViewCell", "TableCell", "MenuItem", "NavigationBar"
    ]

    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "poki.stategraph.io", qos: .utility)
    private let fileURL: URL?
    private var graph = GraphDisk()

    init() {
        let fm = FileManager.default
        let baseDir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        try? fm.createDirectory(at: baseDir, withIntermediateDirectories: true)
        let url = baseDir.appendingPathComponent("poki_state_graph.json")
        self.fileURL = url
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(GraphDisk.self, from: data) {
            self.graph = decoded
        }
    }

    private func persistLocked() {
        guard let url = fileURL, let data = try? JSONEncoder().encode(graph) else { return }
        ioQueue.async {
            try? data.write(to: url, options: .atomic)
        }
    }

    private static func fnv1a64(_ string: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }

    static func nodeID(for screen: PokiCore.NumberedScreen) -> String {
        let interactiveKeys = screen.elements.values
            .filter { fingerprintTypes.contains($0.type) }
            .map { "\($0.type)|\($0.label ?? $0.identifier ?? "")" }
            .filter { !$0.hasSuffix("|") }
            .sorted()
            .prefix(50)

        let keys = interactiveKeys.isEmpty
            ? screen.elements.values.map { "\($0.type)|\($0.label ?? "")" }.filter { $0 != "|" }.sorted().prefix(40)
            : interactiveKeys

        return fnv1a64(screen.bundleID + "\n" + keys.joined(separator: "\n"))
    }

    static func topLabels(for screen: PokiCore.NumberedScreen) -> [String] {
        var seen = Set<String>()
        var labels: [String] = []
        for ref in screen.elements.keys.sorted() {
            guard let el = screen.elements[ref] else { continue }
            let text = (el.label ?? el.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.count <= 48 else { continue }
            let low = text.lowercased()
            if seen.insert(low).inserted {
                labels.append(text)
                if labels.count >= 25 { break }
            }
        }
        return labels
    }

    func recordTransition(
        from preScreen: PokiCore.NumberedScreen,
        to postScreen: PokiCore.NumberedScreen,
        actionJSON: String,
        anchorLabel: String?,
        anchorIdentifier: String?,
        anchorType: String?
    ) {
        let fromID = Self.nodeID(for: preScreen)
        let toID = Self.nodeID(for: postScreen)
        guard fromID != toID else { return }
        let now = Date()
        let bundle = postScreen.bundleID.isEmpty ? preScreen.bundleID : postScreen.bundleID

        lock.lock()
        defer { lock.unlock() }

        graph.nodes[fromID] = StateNode(id: fromID, bundleID: preScreen.bundleID, topLabels: Self.topLabels(for: preScreen), updatedAt: now)
        graph.nodes[toID] = StateNode(id: toID, bundleID: bundle, topLabels: Self.topLabels(for: postScreen), updatedAt: now)

        if let idx = graph.edges.firstIndex(where: {
            $0.fromID == fromID && $0.toID == toID && $0.actionJSON == actionJSON
        }) {
            graph.edges[idx].hits += 1
            graph.edges[idx].failures = 0
            graph.edges[idx].updatedAt = now
        } else {
            graph.edges.append(StateEdge(
                fromID: fromID,
                toID: toID,
                bundleID: bundle,
                actionJSON: actionJSON,
                anchorLabel: anchorLabel,
                anchorIdentifier: anchorIdentifier,
                anchorType: anchorType,
                hits: 1,
                failures: 0,
                updatedAt: now
            ))
            if graph.edges.count > 800 {
                graph.edges.sort { ($0.hits - $0.failures * 2, $0.updatedAt) > ($1.hits - $1.failures * 2, $1.updatedAt) }
                graph.edges.removeLast(graph.edges.count - 800)
                let activeIDs = Set(graph.edges.flatMap { [$0.fromID, $0.toID] })
                graph.nodes = graph.nodes.filter { activeIDs.contains($0.key) }
            }
        }
        persistLocked()
    }

    func recordFailure(fromID: String, toID: String, actionJSON: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let idx = graph.edges.firstIndex(where: {
            $0.fromID == fromID && $0.toID == toID && $0.actionJSON == actionJSON
        }) else { return }
        graph.edges[idx].failures += 1
        if graph.edges[idx].failures >= 3 {
            graph.edges.remove(at: idx)
            let activeIDs = Set(graph.edges.flatMap { [$0.fromID, $0.toID] })
            graph.nodes = graph.nodes.filter { activeIDs.contains($0.key) }
        }
        persistLocked()
    }

    func availableTransitions(for screen: PokiCore.NumberedScreen, limit: Int = 3) -> [String] {
        let currentID = Self.nodeID(for: screen)
        lock.lock()
        let edges = graph.edges
            .filter { $0.fromID == currentID && $0.bundleID == screen.bundleID && $0.failures < 3 }
            .sorted { ($0.hits - $0.failures * 2, $0.updatedAt) > ($1.hits - $1.failures * 2, $1.updatedAt) }
        let nodes = graph.nodes
        lock.unlock()

        return edges.prefix(limit).compactMap { edge in
            let target = nodes[edge.toID]?.topLabels.prefix(2).joined(separator: ", ") ?? edge.toID
            let via = edge.anchorLabel ?? edge.anchorIdentifier ?? "action"
            return "\"\(via)\" -> [\(target)]"
        }
    }

    func shortestPath(bundleID: String, fromID: String, targetLabel: String, maxDepth: Int = 8) -> [StateEdge]? {
        let needle = targetLabel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return nil }

        lock.lock()
        let nodes = graph.nodes
        let edges = graph.edges.filter { $0.bundleID == bundleID && $0.failures < 3 }
        lock.unlock()

        var adj: [String: [StateEdge]] = [:]
        for e in edges { adj[e.fromID, default: []].append(e) }

        var queue: [(nodeID: String, path: [StateEdge])] = [(fromID, [])]
        var visited: Set<String> = [fromID]

        while !queue.isEmpty {
            let current = queue.removeFirst()
            if !current.path.isEmpty,
               let node = nodes[current.nodeID],
               node.topLabels.contains(where: { $0.lowercased().contains(needle) }) {
                return current.path
            }
            guard current.path.count < maxDepth else { continue }
            for edge in (adj[current.nodeID] ?? []).sorted(by: { ($0.hits - $0.failures * 2) > ($1.hits - $1.failures * 2) }) {
                if visited.insert(edge.toID).inserted {
                    queue.append((edge.toID, current.path + [edge]))
                }
            }
        }
        return nil
    }

    func summary(bundleID: String?) -> [String] {
        lock.lock()
        let nodes = graph.nodes.values.filter { bundleID == nil || $0.bundleID == bundleID }
        lock.unlock()
        return nodes
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(20)
            .map { "\($0.bundleID): [\($0.topLabels.prefix(4).joined(separator: ", "))]" }
    }
}
