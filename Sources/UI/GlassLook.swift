import SwiftUI

/// iOS 26's look (iOS 27's too: the system draws its own glass for the same calls): Liquid Glass on the app's chrome
/// (the top bar, the message box and its buttons, the windows and menus, the sidebar), tinted with the theme's own
/// colours, so every theme stays itself. The chats, bubbles and patterns are the theme's, as before. Settings → Look
/// turns it off; before iOS 26 it's the classic look.
enum GlassLook {
    static let key = "nanolocal.look.glass"

    static var available: Bool {
        if #available(iOS 26, *) { return true }
        return false
    }
}

/// Whether the glass look is on (iOS 26 and later, and not turned off).
struct GlassOn: DynamicProperty {
    @AppStorage(GlassLook.key) private var stored = true
    var wrappedValue: Bool { GlassLook.available && stored }
}

/// A window's or menu's panel: glass tinted with the theme's background, rounder as iOS 26's sheets; classic, the
/// theme's panel, its border and shadow as before.
struct GlassPanel: ViewModifier {
    @Environment(ThemeStore.self) private var theme
    @AppStorage(GlassLook.key) private var glass = true
    var fill: RGB? = nil
    var radius: CGFloat = 10

    func body(content: Content) -> some View {
        let p = theme.palette
        if #available(iOS 26, *), glass {
            let shape = RoundedRectangle(cornerRadius: max(radius * 2.4, 24), style: .continuous)
            content
                .glassEffect(.regular.tint((fill ?? p.panel).alpha(0.62).color), in: shape)
                .shadow(color: .black.opacity(0.25), radius: 20, y: 10)
        } else {
            content
                .background { PanelBackground(fill: fill, radius: radius) }
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(p.border.color))
                .shadow(color: .black.opacity(radius > 10 ? 0.35 : 0.45), radius: radius > 10 ? 18 : 16, y: 8)
        }
    }
}

/// The message box: glass with the theme's input colour in it (a red edge while listening); classic, as before.
struct GlassComposer: ViewModifier {
    @Environment(ThemeStore.self) private var theme
    @AppStorage(GlassLook.key) private var glass = true
    let border: RGB
    let listening: Bool

    func body(content: Content) -> some View {
        let p = theme.palette
        if #available(iOS 26, *), glass {
            let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
            content
                .glassEffect(.regular.tint(p.inputBg.alpha(0.55).color).interactive(), in: shape)
                .overlay { if listening { shape.strokeBorder(p.red.alpha(0.6).color) } }
        } else {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            content
                .background(p.inputBg.color, in: shape)
                .overlay { shape.strokeBorder(border.color) }
        }
    }
}

/// A round button's face: glass tinted with `fill` (the send button: the theme's send colour); classic, `fill` in
/// the rounded square it always had.
struct GlassButtonFace: ViewModifier {
    @AppStorage(GlassLook.key) private var glass = true
    let fill: RGB
    var border: RGB? = nil
    var radius: CGFloat = 8
    /// How much of the colour the glass takes (the send button all of it; a plain button a little).
    var strength: Double = 1

    func body(content: Content) -> some View {
        if #available(iOS 26, *), glass {
            content
                .frame(width: 36, height: 36)
                .glassEffect(.regular.tint(fill.alpha(strength).color).interactive(), in: Circle())
        } else {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            content
                .background(fill.color, in: shape)
                .clipShape(shape)
                .overlay { if let border { shape.strokeBorder(border.color) } }
        }
    }
}

/// The top bar's buttons (☰, +, the model): small glass shapes floating over the chat; classic, plain as before.
struct GlassBarItem: ViewModifier {
    @Environment(ThemeStore.self) private var theme
    @AppStorage(GlassLook.key) private var glass = true
    var capsule = false

    func body(content: Content) -> some View {
        if #available(iOS 26, *), glass {
            if capsule {
                content.padding(.horizontal, 14).frame(height: 38)
                    .glassEffect(.regular.tint(theme.palette.bg.alpha(0.35).color).interactive(), in: Capsule())
            } else {
                content.frame(width: 40, height: 40)
                    .glassEffect(.regular.tint(theme.palette.bg.alpha(0.35).color).interactive(), in: Circle())
            }
        } else {
            content
        }
    }
}

/// The sidebar's ground: glass over the chat behind it, with the theme's sidebar colour; classic, that colour.
struct GlassSidebar: ViewModifier {
    @Environment(ThemeStore.self) private var theme
    @AppStorage(GlassLook.key) private var glass = true

    func body(content: Content) -> some View {
        if #available(iOS 26, *), glass {
            content.background {
                Rectangle().fill(.clear)
                    .glassEffect(.regular.tint(theme.palette.sidebarBg.alpha(0.78).color), in: Rectangle())
                    .ignoresSafeArea()
            }
        } else {
            content.background { Rectangle().fill(theme.palette.sidebarBg.color).ignoresSafeArea() }
        }
    }
}

extension View {
    func glassPanel(fill: RGB? = nil, radius: CGFloat = 10) -> some View { modifier(GlassPanel(fill: fill, radius: radius)) }
    func glassButtonFace(_ fill: RGB, border: RGB? = nil, radius: CGFloat = 8, strength: Double = 1) -> some View {
        modifier(GlassButtonFace(fill: fill, border: border, radius: radius, strength: strength))
    }
    func glassBarItem(capsule: Bool = false) -> some View { modifier(GlassBarItem(capsule: capsule)) }
}
