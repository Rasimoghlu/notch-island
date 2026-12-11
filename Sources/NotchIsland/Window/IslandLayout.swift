import AppKit
import NotchIslandCore

/// Shape size per state. Shared by SwiftUI (drawing) and the panel controller (hit-testing),
/// so the clickable area always matches what is on screen.
enum IslandLayout {
    static let expandedWidth: CGFloat = 820
    /// Fixed transparent panel; the black shape morphs inside it. Side margins leave room for the glow.
    static let panelSize = CGSize(width: expandedWidth + 120, height: 600)

    struct Spec: Equatable {
        /// Size of the body. The drawn shape is `topRadius` wider on each side (the "ears").
        var size: CGSize
        var bottomRadius: CGFloat
        /// Concave top corners that flare into the screen edge, like the hardware notch.
        var topRadius: CGFloat = 6
    }

    /// `extra`: room the Overview needs for a long session list (0 for a few sessions).
    static func expandedHeight(_ tab: IslandTab, notch: CGFloat, extra: CGFloat = 0) -> CGFloat {
        switch tab {
        case .overview: return notch + 306 + extra
        case .settings: return notch + 306
        }
    }

    /// Each side of the notch in the working state. The notch itself has no pixels
    /// (it is a cut-out), so content must stay inside these wings.
    static let compactWing: CGFloat = 80

    static let compactDrop: CGFloat = 6

    // Attention feed rows. Fixed heights, so the island can size itself before drawing.
    static let feedRowTall: CGFloat = 54
    static let feedRowShort: CGFloat = 36
    static let feedWorkingRow: CGFloat = 32
    static let feedSectionTitle: CGFloat = 22
    /// Single-session detail (subagents, recent steps) under the one feed row.
    static let feedDetailRow: CGFloat = 24
    static let feedDetailGap: CGFloat = 14
    /// Feed card content height before any extra (base content minus tab and card padding).
    static let feedAvailable: CGFloat = 306 - 42

    /// Extra Overview height beyond the base, so the feed fits; past the cap it scrolls.
    static func feedExtra(attention: [Bool], working: Int) -> CGFloat {
        var h: CGFloat = 0
        if !attention.isEmpty {
            h += feedSectionTitle + attention.reduce(0) { $0 + ($1 ? feedRowTall : feedRowShort) } + CGFloat(attention.count - 1) * 6
        }
        if working > 0 {
            if !attention.isEmpty { h += 12 }
            h += feedSectionTitle + CGFloat(working) * feedWorkingRow + CGFloat(working - 1) * 4
        }
        // Base content height minus tab padding (10 + 20) and card padding (12).
        let available = feedAvailable
        return min(max(0, h - available), 190)
    }

    /// Extra Overview height for the per-model rows under "Weekly" in the usage column.
    static func usageExtra(modelLimits: Int) -> CGFloat {
        CGFloat(min(modelLimits, 4)) * 24 + 30
    }

    // AskUserQuestion card. Heights match `QuestionContent`; the tallest question sets the size
    // so the island does not jump between steps.
    static let questionWidth: CGFloat = 580
    static let questionOptionHeight: CGFloat = 44

    static func questionHeight(_ qs: [ClaudeQuestion]) -> CGFloat {
        let options = CGFloat(max(1, qs.map(\.options.count).max() ?? 1))
        let list = options * questionOptionHeight + (options - 1) * 6
        return 6 + 24 + 12 + 40 + 12 + list + 12 + 32 + 18
    }

    static func compactWidth(_ g: IslandGeometry) -> CGFloat { g.notch.width + 2 * compactWing }

    static func spec(_ s: IslandState, _ g: IslandGeometry, extra: CGFloat = 0) -> Spec {
        let n = g.notch
        switch s.phase {
        case .idle:
            return Spec(size: n, bottomRadius: g.hasNotch ? 10 : n.height / 2, topRadius: 6)
        case .compact:
            // A few points taller than the cut-out so the edge progress along the bottom is visible.
            return Spec(size: CGSize(width: compactWidth(g), height: n.height + compactDrop), bottomRadius: 14, topRadius: 6)
        case .expanded:
            return Spec(size: CGSize(width: expandedWidth, height: expandedHeight(s.tab, notch: n.height, extra: extra)), bottomRadius: 32, topRadius: 12)
        case .alert:
            if let qs = s.needsYou?.questions, !qs.isEmpty {
                return Spec(size: CGSize(width: questionWidth, height: n.height + questionHeight(qs)), bottomRadius: 28, topRadius: 10)
            }
            if let alert = s.needsYou {
                // One more row for "don't ask again" when Claude Code offers it.
                let always: CGFloat = alert.alwaysAllow != nil && alert.requestId != nil ? 42 : 0
                return Spec(size: CGSize(width: 470, height: n.height + 128 + always), bottomRadius: 28, topRadius: 10)
            }
            let rows = CGFloat(max(1, s.visibleAlerts.count))
            return Spec(size: CGSize(width: 420, height: n.height + 16 + rows * 52), bottomRadius: 26, topRadius: 10)
        }
    }
}

/// Finds the screen with the notch (or the main screen) and the notch rectangle on it.
struct ScreenGeometry {
    var screen: NSScreen
    var island: IslandGeometry
    /// Horizontal centre of the notch in global coordinates.
    var centerX: CGFloat

    static func detect() -> ScreenGeometry? {
        let notched = NSScreen.screens.first { $0.safeAreaInsets.top > 0 }
        guard let screen = notched ?? NSScreen.main ?? NSScreen.screens.first else { return nil }
        let f = screen.frame
        if screen.safeAreaInsets.top > 0,
           let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            // Auxiliary areas are the menu-bar strips either side of the notch.
            let width = f.width - left.width - right.width
            let height = screen.safeAreaInsets.top
            let centerX = f.minX + left.width + width / 2
            return ScreenGeometry(screen: screen, island: IslandGeometry(notch: CGSize(width: width, height: height), hasNotch: true),
                                  centerX: centerX)
        }
        // No notch: a small black pill at the top centre, as tall as the menu bar.
        let menuBar = max(24, f.maxY - screen.visibleFrame.maxY)
        return ScreenGeometry(screen: screen, island: IslandGeometry(notch: CGSize(width: 180, height: min(menuBar, 32)), hasNotch: false),
                              centerX: f.midX)
    }
}
