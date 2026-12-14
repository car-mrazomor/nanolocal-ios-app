import SwiftUI

/// The theme in use, for code that has no SwiftUI environment at hand (the model and licence sheets below, which
/// came with the app this one is based on). Reading it in a view's body still follows theme changes: ThemeStore is
/// @Observable, and observation tracks the read however the view reached the store.
@MainActor enum LocalTheme {
    /// Settings → Look → Random theme at launch.
    nonisolated static let randomKey = "nanolocal.randomTheme"
    static let store: ThemeStore = {
        let t = ThemeStore()
        // the themes nanocode's server adds (Tools/gen_server_themes.py): here there is no server to ask
        if let url = Bundle.main.url(forResource: "server-themes", withExtension: "json"), let data = try? Data(contentsOf: url),
           let themes = try? JSONDecoder().decode([String: [String: String]].self, from: data) {
            t.registerServerThemes(themes)
        }
        // Random theme at launch (Settings → Look): a fresh start of the app (closed for good, not just left)
        // picks one of the others. This runs once per process, so coming back to the app changes nothing.
        if UserDefaults.standard.bool(forKey: randomKey),
           let name = t.allThemes.map(\.name).filter({ $0 != t.spec.name }).randomElement() {
            t.pick(name)
        }
        #if DEBUG
        if let name = ProcessInfo.processInfo.environment["NANOCODE_DEV_THEME"] { t.pick(name) }
        #endif
        return t
    }()
}

/// The sheets' colors and fonts, from nanocode's theme (they used a fixed dark pink style before).
@MainActor enum TFTheme {
    private static var p: Palette { LocalTheme.store.palette }
    static var bg: Color { p.bg.color }
    static var surface: Color { p.panel.color }
    static var surfaceRaised: Color { p.inputBg.color }
    static var border: Color { p.border.color }
    static var magenta: Color { p.red.color }
    static var hotpink: Color { p.red.color }
    static var lavender: Color { p.red.color }
    static var deepMagenta: Color { p.sendBtn.color }
    static var text: Color { p.fg.color }
    static var textSoft: Color { p.fg.alpha(0.85).color }
    static var textMuted: Color { p.fg.alpha(0.6).color }
    static var textDim: Color { p.fg.alpha(0.35).color }
    static var success: Color { p.colorSuccess.color }
    static var error: Color { p.colorError.color }
    static var scheme: ColorScheme { LocalTheme.store.scheme }
    static var accentGradient: LinearGradient { LinearGradient(colors: [p.red.color, p.brand.color], startPoint: .leading, endPoint: .trailing) }
    static var userBubbleGradient: LinearGradient { LinearGradient(colors: [p.sendBtn.color, p.sendBtn.color], startPoint: .top, endPoint: .bottom) }
    /// A font at the page's size in px, in the theme's family.
    static func font(_ px: CGFloat, _ weight: Font.Weight = .regular) -> Font { LocalTheme.store.font(px, weight) }
}
