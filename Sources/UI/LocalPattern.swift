import SwiftUI

/// The background pattern, as nanocode's Theme → Pattern: any of its patterns over any theme, back to the theme's own,
/// a new one at random, or a new one by itself every few minutes (Settings → Look).
@MainActor enum LocalPattern {
    nonisolated static let autoKey = "nanolocal.pattern.auto"
    /// Minutes between changes.
    nonisolated static let everyKey = "nanolocal.pattern.every"
    static let everyChoices = [1, 2, 5, 10, 15, 30, 60]
    static let defaultEvery = 2

    static var all: [(id: String, title: String)] { Presets.patterns.map { (id: $0.0, title: $0.1) } }

    static func title(_ id: String) -> String { all.first { $0.id == id }?.title ?? id }

    /// The theme as it comes: its own pattern and the pattern's color, strength, size and speed.
    static func themeDefault(_ theme: ThemeStore) -> ThemeSpec {
        ThemeStore.resolve(theme.spec.name, server: theme.serverThemes, custom: theme.customThemes)
    }

    static func isDefault(_ theme: ThemeStore) -> Bool {
        let d = themeDefault(theme), s = theme.spec
        return s.pattern == d.pattern && s.effectColor == d.effectColor && s.effectIntensity == d.effectIntensity
            && s.effectSize == d.effectSize && s.effectSpeed == d.effectSpeed
    }

    static func set(_ id: String, _ theme: ThemeStore) {
        guard theme.spec.pattern != id else { return }
        var s = theme.spec
        s.pattern = id
        theme.apply(s)
    }

    /// Back to the theme's own pattern.
    static func reset(_ theme: ThemeStore) {
        let d = themeDefault(theme)
        var s = theme.spec
        s.pattern = d.pattern
        s.effectColor = d.effectColor
        s.effectIntensity = d.effectIntensity
        s.effectSize = d.effectSize
        s.effectSpeed = d.effectSpeed
        theme.apply(s)
    }

    /// Another pattern at random (never "None", never the one on now).
    static func shuffle(_ theme: ThemeStore) {
        guard let id = all.map(\.id).filter({ $0 != "none" && $0 != theme.spec.pattern }).randomElement() else { return }
        set(id, theme)
    }
}

/// Changes the pattern every few minutes while the app is on screen, when that's turned on.
struct PatternRotation: ViewModifier {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.scenePhase) private var phase
    @AppStorage(LocalPattern.autoKey) private var auto = false
    @AppStorage(LocalPattern.everyKey) private var every = LocalPattern.defaultEvery

    func body(content: Content) -> some View {
        content.task(id: "\(auto) \(every) \(phase == .active)") {
            guard auto, phase == .active else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(max(1, every) * 60))
                if Task.isCancelled { return }
                LocalPattern.shuffle(theme)
            }
        }
    }
}

/// Themes changing by themselves (Settings → Look): every few minutes, picked at random from the themes you chose
/// (all of them when none are chosen). Random theme at launch picks from the same ones.
@MainActor enum ThemeShuffle {
    nonisolated static let autoKey = "nanolocal.theme.auto"
    nonisolated static let everyKey = "nanolocal.theme.every"
    /// The chosen themes' names, one per line (empty: all).
    nonisolated static let poolKey = "nanolocal.theme.pool"
    static let defaultEvery = 5

    static func pool(_ raw: String) -> Set<String> { Set(raw.split(separator: "\n").map(String.init)) }
    static func raw(_ pool: Set<String>) -> String { pool.sorted().joined(separator: "\n") }

    /// The themes it picks from: the chosen ones that still exist, or all of them.
    static func candidates(_ theme: ThemeStore) -> [String] {
        let all = theme.allThemes.map(\.name)
        let chosen = pool(UserDefaults.standard.string(forKey: poolKey) ?? "")
        let some = all.filter { chosen.contains($0) }
        return some.isEmpty ? all : some
    }

    /// Another theme from the selection (nothing changes when the one on now is the only one).
    static func shuffle(_ theme: ThemeStore) {
        guard let name = candidates(theme).filter({ $0 != theme.spec.name }).randomElement() else { return }
        theme.pick(name)
    }
}

/// Changes the theme every few minutes while the app is on screen, when that's turned on.
struct ThemeRotation: ViewModifier {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.scenePhase) private var phase
    @AppStorage(ThemeShuffle.autoKey) private var auto = false
    @AppStorage(ThemeShuffle.everyKey) private var every = ThemeShuffle.defaultEvery

    func body(content: Content) -> some View {
        content.task(id: "\(auto) \(every) \(phase == .active)") {
            guard auto, phase == .active else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(max(1, every) * 60))
                if Task.isCancelled { return }
                ThemeShuffle.shuffle(theme)
            }
        }
    }
}

/// Settings → Look → Themes to shuffle: which themes the automatic change (and Random theme at launch) picks from.
struct ThemeShuffleWindow: View {
    @Environment(ThemeStore.self) private var theme
    @AppStorage(ThemeShuffle.poolKey) private var poolRaw = ""

    var body: some View {
        let p = theme.palette, all = theme.allThemes
        let pool = ThemeShuffle.pool(poolRaw).intersection(all.map(\.name))
        VStack(alignment: .leading, spacing: 8) {
            Text(pool.isEmpty ? "None chosen: it picks from all \(all.count) themes. Tick the ones you want, a few or many."
                              : "It picks from the \(pool.count) theme\(pool.count == 1 ? "" : "s") ticked here" + (pool.count == 1 ? " (one alone: nothing changes)." : "."))
                .font(theme.font(11)).foregroundStyle(p.fg.alpha(0.6).color).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("All") { poolRaw = ThemeShuffle.raw(Set(all.map(\.name))) }
                    .buttonStyle(PageButtonStyle(radius: 6, height: 28, fontSize: 12))
                Button("None") { poolRaw = "" }
                    .buttonStyle(PageButtonStyle(radius: 6, height: 28, fontSize: 12))
                    .disabled(pool.isEmpty).opacity(pool.isEmpty ? 0.5 : 1)
                Spacer()
                Text("\(pool.count) of \(all.count)").font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(["preset", "custom", "terminal"], id: \.self) { kind in
                        let group = all.filter { $0.kind == kind }
                        if !group.isEmpty {
                            Text(kind == "preset" ? "THEMES" : kind == "custom" ? "YOURS" : "TERMINAL")
                                .font(theme.rem(0.7)).tracking(0.5).foregroundStyle(p.fg.alpha(0.55).color)
                                .padding(.top, 10).padding(.bottom, 4)
                            ForEach(group, id: \.name) { t in
                                let on = pool.contains(t.name)
                                Button {
                                    var s = pool
                                    if on { s.remove(t.name) } else { s.insert(t.name) }
                                    poolRaw = ThemeShuffle.raw(s)
                                } label: {
                                    HStack(spacing: 10) {
                                        CheckBox(on: on)
                                        let c = Palette(t.colors)
                                        HStack(spacing: 0) {
                                            c.bg.color; c.panel.color; c.red.color
                                        }
                                        .frame(width: 36, height: 16)
                                        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(p.border.color))
                                        Text(t.label).font(theme.font(13)).foregroundStyle(p.fg.color)
                                        if t.name == theme.spec.name {
                                            Text("on now").font(theme.font(10)).foregroundStyle(p.red.color)
                                        }
                                        Spacer()
                                    }
                                    .padding(.vertical, 6).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(on ? .isSelected : [])
                            }
                        }
                    }
                }
                .padding(.horizontal, 2)
            }
            .frame(maxHeight: 460)
        }
    }
}
