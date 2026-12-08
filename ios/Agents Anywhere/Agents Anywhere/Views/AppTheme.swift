import SwiftUI

// MARK: - Design tokens (wave 2)
//
// The app used raw black/white opacities everywhere. These tokens keep the
// existing AppTheme call sites working while giving every surface, border and
// semantic color one light/dark definition. Light surfaces are warm neutrals;
// dark surfaces are deep gray, never pure black.

enum AppTheme {
    // MARK: Surfaces

    /// Page background.
    static func surface0(_ scheme: ColorScheme) -> Color { surface(scheme, light: 0xFAF8F5, dark: 0x171513) }
    /// Cards and floating trays.
    static func surface1(_ scheme: ColorScheme) -> Color { surface(scheme, light: 0xF4F1ED, dark: 0x1F1C19) }
    /// Grouped rows, user bubbles, code panels.
    static func surface2(_ scheme: ColorScheme) -> Color { surface(scheme, light: 0xECE8E3, dark: 0x282420) }
    /// Selection fills and pressed states.
    static func surface3(_ scheme: ColorScheme) -> Color { surface(scheme, light: 0xE2DDD6, dark: 0x332E29) }
    /// Outlines around controls and cards.
    static func border(_ scheme: ColorScheme) -> Color { surface(scheme, light: 0xD5CFC7, dark: 0x3E3833) }
    /// Hairline dividers inside lists.
    static func separator(_ scheme: ColorScheme) -> Color { surface(scheme, light: 0xE7E2DB, dark: 0x2E2A26) }

    // MARK: Notices
    //
    // Every transient notice uses the same elevation language: one fill, one
    // hairline and one radius per tier. The floating strip blurs the content
    // behind it; in-flow notices use the solid surface so text stays legible.

    /// Solid fill for notices that sit in the layout flow (inline failure,
    /// details rows).
    static func noticeSurface(_ scheme: ColorScheme) -> Color { surface1(scheme) }

    /// Blurred backing for a notice that floats over the transcript.
    static var noticeMaterial: Material { .regularMaterial }

    /// Hairline shared by all three notice tiers.
    static func noticeBorder(_ scheme: ColorScheme) -> Color { border(scheme) }

    // MARK: Semantic colors

    static func brand(_ scheme: ColorScheme) -> Color { surface(scheme, light: 0x0A57D0, dark: 0x82B7FF) }
    /// Text/icons drawn on top of `brand`.
    static func onBrand(_ scheme: ColorScheme) -> Color { surface(scheme, light: 0xFFFFFF, dark: 0x0B1524) }
    static func success(_ scheme: ColorScheme) -> Color { surface(scheme, light: 0x1E7A45, dark: 0x64D18E) }
    static func warning(_ scheme: ColorScheme) -> Color { surface(scheme, light: 0x8A5A00, dark: 0xF2B85F) }
    static func danger(_ scheme: ColorScheme) -> Color { surface(scheme, light: 0xC02A1E, dark: 0xFF8A80) }
    static func info(_ scheme: ColorScheme) -> Color { surface(scheme, light: 0x1565C0, dark: 0x88CBFF) }

    // MARK: Text and controls (previous API, now token-backed)

    static func appBackground(_ scheme: ColorScheme) -> Color { surface0(scheme) }

    static func primaryText(_ scheme: ColorScheme) -> Color { ink(scheme) }

    static func secondaryText(_ scheme: ColorScheme) -> Color {
        ink(scheme).opacity(scheme == .dark ? 0.68 : 0.62)
    }

    static func primaryControlBackground(_ scheme: ColorScheme) -> Color { ink(scheme) }

    static func primaryControlForeground(_ scheme: ColorScheme) -> Color { surface0(scheme) }

    static func primaryControlHighlight(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? surface3(scheme).opacity(0.52) : surface0(scheme).opacity(0.34)
    }

    static func secondaryControlStroke(_ scheme: ColorScheme) -> Color { border(scheme) }

    static func glassScrim(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? surface0(scheme).opacity(0.55) : ink(scheme).opacity(0.42)
    }

    /// Scrim over the main card while the drawer is open. A hard-coded white
    /// overlay washed the card grey in dark mode; darken instead, and only
    /// lightly in light mode.
    static func drawerScrim(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? surface0(scheme).opacity(0.45) : ink(scheme).opacity(0.08)
    }

    static func controlShadow(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? .clear : ink(scheme).opacity(0.08)
    }

    static func groupedFill(_ scheme: ColorScheme) -> Color { surface2(scheme) }

    static func sidebarSelectionFill(_ scheme: ColorScheme) -> Color { surface3(scheme) }

    // MARK: Private palette

    /// Primary text color; also the ink used to derive translucent strokes.
    private static func ink(_ scheme: ColorScheme) -> Color {
        surface(scheme, light: 0x1C1A17, dark: 0xF2EEE8)
    }

    private static func surface(_ scheme: ColorScheme, light: UInt32, dark: UInt32) -> Color {
        rgb(scheme == .dark ? dark : light)
    }

    private static func rgb(_ value: UInt32) -> Color {
        Color(.sRGB,
              red: Double((value >> 16) & 0xFF) / 255,
              green: Double((value >> 8) & 0xFF) / 255,
              blue: Double(value & 0xFF) / 255,
              opacity: 1)
    }
}

// MARK: - Corner radii

/// Five steps only. Call sites pass `style: .continuous` alongside these so
/// nested cards keep the same silhouette.
enum AppRadius {
    static let xs: CGFloat = 6
    static let sm: CGFloat = 10
    static let md: CGFloat = 16
    /// Large floating notices and single-purpose cards.
    static let lg: CGFloat = 20
    static let pill: CGFloat = 999
}

// MARK: - Typography

/// Dynamic Type roles for chat text, reasoning and metadata.
enum AppTypography {
    static let bodyText: Font = .body
    static let thought: Font = .footnote
    static let meta: Font = .caption.weight(.medium)
}

// MARK: - Layout

enum AppLayout {
    /// Shared reading column for chat and session creation pages.
    static let readingColumn: CGFloat = 760
}
