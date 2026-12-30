import SwiftUI

/// nanolocal's own look: the cicada. Each theme's logo is the cicada in its accent (Resources/cicada, the left half in
/// the theme's red, the right half 30% dimmer); a theme without one gets the same made from its colors. The app
/// icons are the cicada on each theme's background, and two plain ones (Resources/Icons.xcassets).
enum LocalLook {
    private static var cache: [String: UIImage] = [:]

    static func logo(_ theme: ThemeStore) -> UIImage {
        let name = theme.spec.name
        if let img = cache[name] { return img }
        let img: UIImage
        if let path = Bundle.main.path(forResource: name, ofType: "png", inDirectory: "cicada"), let file = UIImage(contentsOfFile: path) {
            img = file
        } else {
            img = tinted(theme.palette.red)
        }
        cache[name] = img
        return img
    }

    /// The cicada's shape in `accent` (left) and 30% dimmer (right), as the logos were made.
    private static func tinted(_ accent: RGB) -> UIImage {
        guard let path = Bundle.main.path(forResource: "midnight", ofType: "png", inDirectory: "cicada"),
              let shape = UIImage(contentsOfFile: path) else { return UIImage() }
        let size = shape.size
        let format = UIGraphicsImageRendererFormat(); format.scale = shape.scale
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let r = CGRect(origin: .zero, size: size)
            UIColor(accent.color).setFill(); ctx.fill(CGRect(x: 0, y: 0, width: size.width / 2, height: size.height))
            UIColor(accent.mix(RGB(hex: "#000000"), 0.3).color).setFill()
            ctx.fill(CGRect(x: size.width / 2, y: 0, width: size.width / 2, height: size.height))
            shape.draw(in: r, blendMode: .destinationIn, alpha: 1)
        }
    }

    /// The app icons to pick from: each theme's, then the plain ones.
    static let icons: [(id: String, label: String)] = [
        "midnight", "dark", "light", "cyberpunk", "retrowave", "forest", "ocean", "ume", "terminal", "organs", "gpt", "claude",
        "cute", "eclipse", "porcelain", "arcade", "blueprint", "monolith", "yoyo",
    ].map { ($0, $0) } + [("basic-dark", "mono dark"), ("basic-light", "mono light")]

    /// The scarab: as drawn, then in each theme's colours.
    static let scarabs: [(id: String, label: String)] = [("scarab", "original")] + [
        "midnight", "dark", "light", "cyberpunk", "retrowave", "forest", "ocean", "ume", "terminal", "organs", "gpt", "claude",
        "cute", "eclipse", "porcelain", "arcade", "blueprint", "monolith", "yoyo",
    ].map { ("scarab-" + $0, $0) }

    /// The icon in use (no alternate icon: the main one, the cicada on midnight).
    static var currentIcon: String {
        guard let n = UIApplication.shared.alternateIconName, n.hasPrefix("Icon-") else { return "midnight" }
        return String(n.dropFirst(5))
    }

    static func label(_ id: String) -> String {
        if let s = scarabs.first(where: { $0.id == id }) { return s.id == "scarab" ? "scarab" : "scarab " + s.label }
        return icons.first { $0.id == id }?.label ?? id
    }
}

/// The app icon window: every cicada icon, then the scarabs; tap one to use it.
struct LocalIconPicker: View {
    @Environment(ThemeStore.self) private var theme
    @State private var current = LocalLook.currentIcon

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 12) {
            grid(LocalLook.icons)
            Text("Scarab").font(theme.font(11, .semibold)).foregroundStyle(p.fg.alpha(0.55).color).padding(.top, 6)
            grid(LocalLook.scarabs)
            if !UIApplication.shared.supportsAlternateIcons {
                Text("This device can't change the app icon.").font(theme.font(11)).foregroundStyle(p.colorWarning.color)
            }
        }
    }

    private func grid(_ icons: [(id: String, label: String)]) -> some View {
        let p = theme.palette
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 58, maximum: 72), spacing: 10)], spacing: 12) {
                ForEach(icons, id: \.id) { icon in
                    let on = icon.id == current
                    Button { set(icon.id) } label: {
                        VStack(spacing: 5) {
                            IconPreview(id: icon.id).frame(width: 52, height: 52)
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(on ? p.red.color : p.border.color, lineWidth: on ? 2 : 1))
                                .overlay(alignment: .topTrailing) {
                                    if on {
                                        Icon("check", size: 9, color: p.bg.color, strokeWidth: 3.5).frame(width: 16, height: 16)
                                            .background(p.red.color, in: Circle()).offset(x: 5, y: -5)
                                            .transition(.scale.combined(with: .opacity))
                                    }
                                }
                                .scaleEffect(on ? 1 : 0.94)
                            Text(icon.label).font(theme.font(10)).foregroundStyle(on ? p.red.color : p.fg.alpha(0.55).color)
                                .lineLimit(1).truncationMode(.tail)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
    }

    private func set(_ id: String) {
        guard UIApplication.shared.supportsAlternateIcons, id != current else { return }
        let was = current
        withAnimation(.easeOut(duration: 0.15)) { current = id }
        UIApplication.shared.setAlternateIconName(id == "midnight" ? nil : "Icon-" + id) { error in
            if error != nil { DispatchQueue.main.async { current = was } }
        }
    }
}

/// One app icon, as a picture (its preview in the asset catalog).
struct IconPreview: View {
    let id: String
    var body: some View {
        GeometryReader { g in
            Image("Preview-Icon-" + id).resizable().interpolation(.high).scaledToFill()
                .frame(width: g.size.width, height: g.size.height)
                .clipShape(RoundedRectangle(cornerRadius: g.size.width * 0.23, style: .continuous))
        }
    }
}
