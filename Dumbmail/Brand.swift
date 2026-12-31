import SwiftUI
import AppKit
import CoreText

/// dumbmail's brand: colors, type, and the few shape tokens, in one place.
/// Colors come from the asset catalog (Brand*.colorset), so each has a light and a dark value.
/// Fonts are IBM Plex Mono and IBM Plex Sans, bundled in the app and registered at launch.
nonisolated enum Brand {

    // MARK: - Colors (SwiftUI)

    /// The page: message list, reader (plain text), Compose's text.
    static var paper: Color { Color("BrandPaper") }
    /// Sunken chrome around the page: column header row, command bar and status line.
    static var paperSunken: Color { Color("BrandPaperSunken") }
    /// Text set explicitly (AppKit text views, text on paper where a color is chosen).
    static var ink: Color { Color("BrandInk") }
    /// Quieter text set explicitly: addresses, dates, quoted lines, key-hint labels.
    static var inkMuted: Color { Color("BrandInkMuted") }
    /// Hairlines between panes and rows. Decorative only, never a control's border.
    static var rule: Color { Color("BrandRule") }
    /// The brand color, as a fill: selection, stripes, the cursor. Never text on paper.
    static var amber: Color { Color("BrandAmber") }
    /// Text and icons on an amber fill, in both themes.
    static var onAmber: Color { Color("BrandOnAmber") }
    /// Amber when it has to be text or an icon on paper: warnings, the unread mark, tree lines.
    static var amberInk: Color { Color("BrandAmberInk") }
    /// Links in plain-text mail, and anything that reads as a link.
    static var link: Color { Color("BrandLink") }
    /// Errors and destructive states, always beside a word or icon.
    static var danger: Color { Color("BrandDanger") }
    /// Done, sent, saved, always beside a word or icon.
    static var success: Color { Color("BrandSuccess") }

    // MARK: - Colors (AppKit), for NSTextView and other AppKit views

    nonisolated enum NS {
        static var paper: NSColor { NSColor(named: "BrandPaper") ?? .textBackgroundColor }
        static var paperSunken: NSColor { NSColor(named: "BrandPaperSunken") ?? .controlBackgroundColor }
        static var ink: NSColor { NSColor(named: "BrandInk") ?? .textColor }
        static var inkMuted: NSColor { NSColor(named: "BrandInkMuted") ?? .secondaryLabelColor }
        static var rule: NSColor { NSColor(named: "BrandRule") ?? .separatorColor }
        static var amber: NSColor { NSColor(named: "BrandAmber") ?? .systemOrange }
        static var amberInk: NSColor { NSColor(named: "BrandAmberInk") ?? .systemOrange }
        static var link: NSColor { NSColor(named: "BrandLink") ?? .linkColor }
        static var danger: NSColor { NSColor(named: "BrandDanger") ?? .systemRed }
    }

    // MARK: - Type

    /// PostScript names. Medium and SemiBold are separate families in IBM Plex's TTFs, so
    /// `.fontWeight(.semibold)` on a Plex font won't find them: ask for the weight here instead.
    private static func monoName(_ weight: Font.Weight, italic: Bool = false) -> String {
        if italic { return "IBMPlexMono-Italic" }
        switch weight {
        case .bold, .heavy, .black: return "IBMPlexMono-Bold"
        case .semibold: return "IBMPlexMono-SmBld"
        case .medium: return "IBMPlexMono-Medm"
        default: return "IBMPlexMono"
        }
    }

    private static func sansName(_ weight: Font.Weight, italic: Bool = false) -> String {
        if italic { return "IBMPlexSans-Italic" }
        switch weight {
        case .bold, .heavy, .black: return "IBMPlexSans-Bold"
        case .semibold: return "IBMPlexSans-SmBld"
        case .medium: return "IBMPlexSans-Medm"
        default: return "IBMPlexSans"
        }
    }

    /// macOS's point sizes for the text styles, so `Brand.mono(.callout)` matches
    /// `.system(.callout, design: .monospaced)` in size.
    static func pointSize(_ style: Font.TextStyle) -> CGFloat {
        switch style {
        case .largeTitle: return 26
        case .title: return 22
        case .title2: return 17
        case .title3: return 15
        case .headline, .body: return 13
        case .callout: return 12
        case .subheadline: return 11
        case .footnote, .caption, .caption2: return 10
        default: return 13
        }
    }

    /// IBM Plex Mono at a text style's size: replaces `.system(style, design: .monospaced)`.
    static func mono(_ style: Font.TextStyle = .body, weight: Font.Weight = .regular, italic: Bool = false) -> Font {
        .custom(monoName(weight, italic: italic), size: pointSize(style), relativeTo: style)
    }

    /// IBM Plex Mono at an exact size: replaces `.system(size: n, design: .monospaced)`.
    static func mono(size: CGFloat, weight: Font.Weight = .regular, italic: Bool = false) -> Font {
        .custom(monoName(weight, italic: italic), fixedSize: size)
    }

    /// IBM Plex Sans at a text style's size: for the app's own proportional text (not native controls).
    static func sans(_ style: Font.TextStyle = .body, weight: Font.Weight = .regular, italic: Bool = false) -> Font {
        .custom(sansName(weight, italic: italic), size: pointSize(style), relativeTo: style)
    }

    /// IBM Plex Sans at an exact size: the reader's proportional plain text.
    static func sans(size: CGFloat, weight: Font.Weight = .regular, italic: Bool = false) -> Font {
        .custom(sansName(weight, italic: italic), fixedSize: size)
    }

    /// AppKit: replaces `NSFont.monospacedSystemFont(ofSize:weight:)`.
    static func nsMono(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let name: String
        switch weight {
        case .bold, .heavy, .black: name = "IBMPlexMono-Bold"
        case .semibold: name = "IBMPlexMono-SmBld"
        case .medium: name = "IBMPlexMono-Medm"
        default: name = "IBMPlexMono"
        }
        return NSFont(name: name, size: size) ?? .monospacedSystemFont(ofSize: size, weight: weight)
    }

    /// AppKit: replaces `NSFont.systemFont(ofSize:)` for the reader's proportional text.
    static func nsSans(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let name: String
        switch weight {
        case .bold, .heavy, .black: name = "IBMPlexSans-Bold"
        case .semibold: name = "IBMPlexSans-SmBld"
        case .medium: name = "IBMPlexSans-Medm"
        default: name = "IBMPlexSans"
        }
        return NSFont(name: name, size: size) ?? .systemFont(ofSize: size, weight: weight)
    }

    /// Call once at launch, before any window appears (the App's `init`).
    /// Finds the bundled IBMPlex*.ttf files wherever Xcode copied them and registers them for this process.
    /// Also Google Sans Medium, for Sign in with Google (GoogleSignInButton.swift; cut to Latin from
    /// the Google Fonts variable font at wght 500, opsz 17).
    static func registerFonts() {
        let bundle = Bundle.main
        let urls = (bundle.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [])
            + (bundle.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") ?? [])
        let ours = urls.filter { $0.lastPathComponent.hasPrefix("IBMPlex") || $0.lastPathComponent.hasPrefix("GoogleSans") }
        CTFontManagerRegisterFontURLs(ours as CFArray, .process, true, nil)
        #if DEBUG
        for name in ["IBMPlexMono", "IBMPlexMono-SmBld", "IBMPlexSans", "GoogleSans-TextMedium"] where NSFont(name: name, size: 12) == nil {
            print("Brand: font \(name) didn't register; are the TTFs in the app target's resources?")
        }
        #endif
    }

    // MARK: - Shape

    nonisolated enum Space {
        static let s1: CGFloat = 4
        static let s2: CGFloat = 8
        static let s4: CGFloat = 16
        static let s6: CGFloat = 24
    }

    nonisolated enum Radius {
        /// Key-hint chips, label tags, the cursor.
        static let sm: CGFloat = 4
        /// Reader cards, buttons, fields, notices.
        static let md: CGFloat = 8
        /// Sheets and popovers.
        static let lg: CGFloat = 16
    }
}

/// A single-key hint drawn the way Pine did: the key in reverse video.
/// `KeyCap("a")` then the command's name in `Brand.inkMuted`.
struct KeyCap: View {
    let key: String
    var enabled = true

    init(_ key: String, enabled: Bool = true) {
        self.key = key
        self.enabled = enabled
    }

    var body: some View {
        Text(key)
            .font(Brand.mono(.callout, weight: .medium))
            .foregroundStyle(Brand.paper)
            .padding(.horizontal, 4)
            .frame(minWidth: 18)
            .background(Brand.ink, in: RoundedRectangle(cornerRadius: Brand.Radius.sm))
            .opacity(enabled ? 1 : 0.35)
            .accessibilityHidden(true)
    }
}
