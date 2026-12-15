// This file is retired. Its contents moved, module by module, into
// `native/ios/PokiCore/Sources/PokiAgent/`, the eight-module agent layer described in the
// README, and every name gained a `Poki…` prefix so it cannot clash with PokiCore's own:
//
//   Core.swift             PokiAction, PokiElement, PokiPoint/Rect/Size/Frame,
//                          PokiSnapshot/PokiRawScreen, PokiDeviceDriver, PokiDecisionModel,
//                          PokiApprovalGate, PokiAgentError
//   Routines.swift         PokiTextNormalizer (Turkish suffix + accent folding,
//                          Jaro-Winkler + Damerau-Levenshtein), PokiAppFinder, direct launch
//   Screen.swift           PokiSafePoint (safe inner point, Dynamic Island / home-indicator
//                          masks), PokiScreenNumberer (Set-of-Mark, OCR fallback),
//                          PokiLoadingDetector, PokiSettleDetector, PokiScreenReader
//   StateGraph.swift       PokiStateGraph (3-stage backtrack, name+role+bucket blacklist)
//   Humanize.swift         PokiVerifiedClipboard (verified paste, Allow Paste, typed fallback)
//   ActionReflector.swift  PokiActionReflector (did the move get anywhere?)
//   MemoryPages.swift      PokiShortMemory (rolling one-line note, critical facts, rules)
//   PiLoop.swift           PokiPiLoop (one-step rule, settle, reflect, System 1 / System 2)
//   WDADriver.swift        PokiWDADriver (PokiDeviceDriver on PokiCore's Runner)
//
// `Package.swift` declares the `PokiAgent` target and library. Build with
// `swift build --package-path native/ios/PokiCore`.
//
// Kept only so links to this path do not 404.
