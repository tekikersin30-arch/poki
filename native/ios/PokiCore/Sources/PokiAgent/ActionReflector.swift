import Foundation

// MARK: - PokiAgent · ActionReflector (README rule 4: did the move get anywhere?)
//
// After a move the screen is read again and compared with the screen the move was chosen
// on. A spinner or a running animation is not a stall. Two stalls in a row on the same
// settled screen mean System 1 is stuck: System 2 is called with the one-line goal and the
// two forbidden moves.

public enum PokiProgress: String, Sendable, Equatable {
    /// The screen changed (settled, and the new frame differs from the old one).
    case moved
    /// The same settled screen: the move changed nothing.
    case stalled
    /// Something is still loading or animating; the screen cannot be judged yet.
    case animating
    /// The app came to the front that the move aimed at.
    case launched
    /// The phone is locked, in Guided Access, or behind a passcode/payment sheet.
    case needsOwner
}

public struct PokiReflection: Sendable {
    public var progress: PokiProgress
    public var note: String
    public var diffRatio: Double
    /// The element that was tapped, when the move named one.
    public var failedElement: PokiElement?
    public var landedBundleID: String?
}

public struct PokiActionReflector: Sendable {
    /// Below this the settled screen counts as unchanged (README: < %0.8).
    public var stillThreshold: Double

    public init(stillThreshold: Double = 0.008) {
        self.stillThreshold = stillThreshold
    }

    /// Compare the screen before the move with the screen after it settled.
    public func reflect(
        action: PokiAction,
        before: PokiSnapshot,
        after: PokiSnapshot,
        tappedElement: PokiElement? = nil
    ) -> PokiReflection {
        if after.isLockedOrProtected {
            return PokiReflection(progress: .needsOwner, note: "Kilitli ekran / Guided Access",
                                  diffRatio: 1, failedElement: tappedElement, landedBundleID: after.bundleID)
        }
        if after.isBlankOrCensored {
            return PokiReflection(progress: .needsOwner, note: "Siyah/sansürlü ekran (şifre, Apple Pay)",
                                  diffRatio: 1, failedElement: tappedElement, landedBundleID: after.bundleID)
        }
        if after.isAnimating {
            return PokiReflection(progress: .animating, note: "Yükleme sürüyor",
                                  diffRatio: 1, failedElement: nil, landedBundleID: after.bundleID)
        }
        if case .launchApp = action {
            let landed = after.bundleID != before.bundleID && after.bundleID != nil
            return PokiReflection(progress: landed ? .launched : .moved,
                                  note: landed ? "Uygulama öne geldi: \(after.bundleID ?? "-")" : "Başlatma gönderildi",
                                  diffRatio: landed ? 1 : 0, failedElement: nil, landedBundleID: after.bundleID)
        }
        let ratio: Double
        if let a = before.frame, let b = after.frame {
            ratio = a.difference(from: b)
        } else {
            ratio = before.imageHash == after.imageHash ? 0 : 1
        }
        // A bundle change is progress even when the two frames look alike (a dark app
        // opening on a dark screen).
        if let b = before.bundleID, let a = after.bundleID, b != a {
            return PokiReflection(progress: .moved, note: "Uygulama değişti: \(a)",
                                  diffRatio: max(ratio, 1), failedElement: nil, landedBundleID: a)
        }
        if ratio < stillThreshold {
            return PokiReflection(progress: .stalled, note: "Ekran değişmedi",
                                  diffRatio: ratio, failedElement: tappedElement, landedBundleID: after.bundleID)
        }
        return PokiReflection(progress: .moved, note: "Ekran ilerledi (\(Int(ratio * 100))%)",
                              diffRatio: ratio, failedElement: nil, landedBundleID: after.bundleID)
    }

    /// A written text: did it read back in the field? (Used on top of `reflect` for
    /// `.pasteText` / `.typeText`.)
    public func textLanded(_ text: String, in element: PokiElement?, after: PokiSnapshot) -> Bool {
        guard let element else { return false }
        let needle = PokiTextNormalizer.fold(String(text.prefix(6)))
        guard !needle.isEmpty else { return true }
        for e in after.elements where e.frame.intersects(element.frame) {
            let hay = PokiTextNormalizer.fold((e.value ?? "") + " " + e.label)
            if hay.contains(needle) { return true }
        }
        return false
    }
}
