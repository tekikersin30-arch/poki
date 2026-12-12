import Foundation

/// Hücre birleştirme (Cell collapsing), Salience sıralaması ve StateGraph yardımcılarını
/// Core.swift'i şişirmeden ayrı dosyada tutar.
enum ScreenEnhancer {
    static let sharedGraph = StateGraphStore()

    private static let containerTypes: Set<String> = ["Cell", "CollectionViewCell", "TableCell"]
    private static let collapsibleChildTypes: Set<String> = ["StaticText", "Other"]
    private static let interactiveTypes: Set<String> = [
        "Button", "TextField", "SecureTextField", "SearchField", "Switch",
        "Slider", "PickerWheel", "Adjustable", "SegmentedControl", "Tab",
        "Link", "MenuItem", "Cell", "CollectionViewCell", "TableCell"
    ]

    private static func leadingRef(from line: String) -> Int? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        var idx = trimmed.startIndex
        if trimmed[idx] == "+" || trimmed[idx] == "~" {
            idx = trimmed.index(after: idx)
        }
        if idx < trimmed.endIndex, trimmed[idx] == "[" {
            idx = trimmed.index(after: idx)
        }
        var digits = ""
        while idx < trimmed.endIndex, trimmed[idx].isNumber {
            digits.append(trimmed[idx])
            idx = trimmed.index(after: idx)
        }
        guard !digits.isEmpty, idx < trimmed.endIndex else { return nil }
        let next = trimmed[idx]
        guard next == " " || next == "]" || next == "." || next == ":" || next == "\t" else { return nil }
        return Int(digits)
    }

    private static func containsCenter(_ outer: Element, _ inner: Element) -> Bool {
        let cx = inner.frame.x + inner.frame.width / 2.0
        let cy = inner.frame.y + inner.frame.height / 2.0
        return outer.frame.contains((cx, cy))
    }

    /// Cell içindeki salt-metin satırlarını birleştirir ve öğeleri Salience puanına göre sıralar (sınır koymaz).
    static func enhance(_ text: String, screen: PokiCore.NumberedScreen?, full: Bool) -> String {
        guard !full, let elements = screen?.elements, !elements.isEmpty else { return text }

        let isLandscape = elements.values.contains { $0.frame.x + $0.frame.width > 450 }
        let viewH = isLandscape ? 393.0 : 852.0

        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var headerLines: [String] = []
        var itemLines: [(ref: Int, line: String, el: Element)] = []
        var footerLines: [String] = []
        var seenItem = false

        for line in lines {
            if let ref = leadingRef(from: line), let el = elements[ref] {
                seenItem = true
                itemLines.append((ref, line, el))
            } else if !seenItem {
                headerLines.append(line)
            } else {
                footerLines.append(line)
            }
        }

        guard itemLines.count > 1 else { return text }

        // 1) Cell / Hücre Birleştirme
        let cellItems = itemLines.filter { containerTypes.contains($0.el.type) }
        var extraByCellRef: [Int: [String]] = [:]
        var droppedChildRefs: Set<Int> = []

        if !cellItems.isEmpty {
            for item in itemLines {
                guard collapsibleChildTypes.contains(item.el.type) else { continue }
                let labelText = (item.el.label ?? item.el.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !labelText.isEmpty else { continue }
                if let parentCell = cellItems.first(where: { $0.ref != item.ref && containsCenter($0.el, item.el) }) {
                    if !parentCell.line.localizedCaseInsensitiveContains(labelText),
                       !(extraByCellRef[parentCell.ref]?.contains(where: { $0.caseInsensitiveCompare(labelText) == .orderedSame }) ?? false) {
                        extraByCellRef[parentCell.ref, default: []].append(labelText)
                    }
                    droppedChildRefs.insert(item.ref)
                }
            }
        }

        var mergedItems: [(ref: Int, line: String, el: Element)] = []
        for item in itemLines {
            if droppedChildRefs.contains(item.ref) { continue }
            if let extras = extraByCellRef[item.ref], !extras.isEmpty {
                let suffix = " | " + extras.joined(separator: " | ")
                mergedItems.append((item.ref, item.line + suffix, item.el))
            } else {
                mergedItems.append(item)
            }
        }

        // 2) Salience Sıralaması (10 öğe sınırı yok; tüm öğeler korunur)
        let sortedItems = mergedItems.sorted { a, b in
            score(a.el, viewH: viewH) > score(b.el, viewH: viewH)
        }

        var result = headerLines + sortedItems.map(\.line)
        if !droppedChildRefs.isEmpty {
            result.append("collapsed_children: \(droppedChildRefs.count) text lines merged into cells")
        }
        result.append(contentsOf: footerLines)
        return result.joined(separator: "\n")
    }

    private static func score(_ el: Element, viewH: Double) -> Double {
        let interactiveBonus = interactiveTypes.contains(el.type) ? 1000.0 : 0.0
        let areaScore = min(el.frame.width * el.frame.height, 40_000.0) / 1000.0
        let cy = el.frame.y + el.frame.height / 2.0
        let centerScore = max(0.0, 20.0 - abs(cy - viewH / 2.0) / 30.0)
        return interactiveBonus + areaScore + centerScore
    }

    static func recordTransition(pre: PokiCore.NumberedScreen?, post: PokiCore.NumberedScreen?, actions: [JSON]) {
        guard let pre, let post, actions.count == 1 else { return }
        let act = actions[0]
        guard act["graph"] == nil, act["macro"] == nil else { return }

        var anchorLabel: String?
        var anchorIdentifier: String?
        var anchorType: String?
        if let ref = act["tap"]?.int ?? act["ref"]?.int, let el = pre.elements[ref] {
            anchorLabel = el.label
            anchorIdentifier = el.identifier
            anchorType = el.type
        }
        sharedGraph.recordTransition(
            from: pre,
            to: post,
            actionJSON: act.serialized(),
            anchorLabel: anchorLabel,
            anchorIdentifier: anchorIdentifier,
            anchorType: anchorType
        )
    }
}
        if let screen {
                        let hints = sharedGraph.availableTransitions(for: screen)
                        if !hints.isEmpty {
                                            result.append("known_routes: \(hints.joined(separator: " | "))")
                        }
        }
