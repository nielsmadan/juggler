import SwiftUI

enum CyclingColors {
    static let palette: [Color] = [
        Color(red: 212 / 255, green: 67 / 255, blue: 67 / 255), // #d44343 red
        Color(red: 255 / 255, green: 180 / 255, blue: 0 / 255), // #ffb400 yellow
        Color(red: 144 / 255, green: 104 / 255, blue: 212 / 255), // #9068d4 purple
        Color(red: 75 / 255, green: 177 / 255, blue: 223 / 255), // #4bb1df blue
        Color(red: 158 / 255, green: 212 / 255, blue: 80 / 255) // #9ed450 green
    ]

    static let paletteRGB: [[Int]] = [
        [212, 67, 67],
        [255, 180, 0],
        [144, 104, 212],
        [75, 177, 223],
        [158, 212, 80]
    ]

    // 50% brightness variant for pane backgrounds
    static let darkPaletteRGB: [[Int]] = [
        [106, 34, 34],
        [128, 90, 0],
        [72, 52, 106],
        [38, 89, 112],
        [79, 106, 40]
    ]
}

extension CyclingColors {
    /// Full-strength palette color at `index` (wraps).
    static func color(at index: Int) -> Color {
        palette[((index % palette.count) + palette.count) % palette.count]
    }

    /// Palette color at `index` scaled by `factor` (1.0 = full, 0.5 = half-brightness).
    static func dimColor(at index: Int, factor: Double) -> Color {
        let count = paletteRGB.count
        let rgb = paletteRGB[((index % count) + count) % count]
        return Color(
            red: Double(rgb[0]) * factor / 255,
            green: Double(rgb[1]) * factor / 255,
            blue: Double(rgb[2]) * factor / 255
        )
    }
}

/// Layout + sizing constants for the busy-time bar chart in the monitor window.
enum StatsChart {
    static let barMinWidth: CGFloat = 56
    static let barMaxWidth: CGFloat = 80
    static let barGap: CGFloat = 6
    static let horizontalPadding: CGFloat = 12
    /// Tiny floor so a near-zero day still shows a visible foot under its label.
    static let barMinHeight: CGFloat = 3
    static let height: CGFloat = 104
    /// Brightness factor applied to non-today bars (full-strength * factor).
    static let barDimFactor: Double = 0.32
}

/// Geometry constants for the per-row Turn / Today corner tabs (see `BusyStatsCorner`).
enum BusyStatsCornerLayout {
    static let tabHeight: CGFloat = 20
    /// Horizontal distance the top-left corner of each tab is shifted right —
    /// creates the slanted left edge.
    static let tabDiagonalOffset: CGFloat = 9
    /// How far the Turn tab tucks underneath the Today tab's diagonal.
    /// Defined as `tabDiagonalOffset` so the tabs kiss at the top without a gap.
    static let tabOverlap: CGFloat = tabDiagonalOffset
    static let estimatedTodayTabWidth: CGFloat = 65
}

/// Geometry constants for the session row's state badge (icon + "idle"/"working" label).
enum StateBadgeLayout {
    static let frameWidth: CGFloat = 70
    static let trailingPadding: CGFloat = 4
}

enum SessionRowActionLayout {
    static let buttonSize: CGFloat = 16
    static let verticalSpacing: CGFloat = 2
    static let trailingPadding: CGFloat = 4

    struct Metrics: Equatable {
        let buttonHeight: CGFloat
        let iconSize: CGFloat
        let spacing: CGFloat
    }

    static func metrics(actionCount: Int, availableHeight: CGFloat) -> Metrics {
        guard actionCount > 0 else { return Metrics(buttonHeight: 0, iconSize: 0, spacing: 0) }
        let height = max(0, availableHeight)
        let count = CGFloat(actionCount)
        let spacing = actionCount > 1 ? min(verticalSpacing, height / (count * 8)) : 0
        let buttonHeight = min(buttonSize, max(0, (height - spacing * (count - 1)) / count))
        return Metrics(buttonHeight: buttonHeight, iconSize: min(11, buttonHeight * 0.8), spacing: spacing)
    }

    static func topOffset(rowVerticalPadding: CGFloat) -> CGFloat {
        -max(0, rowVerticalPadding)
    }

    static func width(showsActions: Bool) -> CGFloat {
        showsActions ? buttonSize + trailingPadding : 0
    }
}

/// Geometry constants for session rows in the monitor window.
enum SessionMonitorRowLayout {
    struct Insets {
        let horizontal: CGFloat
        let vertical: CGFloat
    }

    /// Floors every row's content height so a row stays aligned with its
    /// neighbors when its slot rows are hidden.
    static let contentMinHeight: CGFloat = 56
    static let titleToSlotsSpacing: CGFloat = 8
    static let listInsets = Insets(horizontal: 0, vertical: 4)
    static let scrollInsets = Insets(horizontal: 16, vertical: 8)
}

enum MenuBarLayout {
    static let sessionListMaxHeight: CGFloat = 480
}

enum SettingsLayout {
    static let minimumContentSize = CGSize(width: 480, height: 400)
    private static let defaultContentSize = CGSize(width: 720, height: 600)
    private static let screenMargin: CGFloat = 40

    static func initialContentSize(screenVisibleSize: CGSize?) -> CGSize {
        guard let screenVisibleSize else { return defaultContentSize }
        let availableHeight = screenVisibleSize.height - screenMargin
        return CGSize(
            width: min(defaultContentSize.width, max(minimumContentSize.width, screenVisibleSize.width)),
            height: min(defaultContentSize.height, max(minimumContentSize.height, availableHeight))
        )
    }
}

enum SystemSettingsURL {
    static let automation = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!
    static let notifications = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Notifications"
    )!
}
