import SwiftUI

@main
struct NanocodeLocalApp: App {
    // Only for the background model download: the system hands finished transfers to the app delegate.
    @UIApplicationDelegateAdaptor(TensorFoldAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            RootView().environment(LocalTheme.store)
                // nanocode://add?url=…&key=…, nanocode://join?url=…&code=…: the Servers window, filled in
                .onOpenURL { Connections.shared.handle($0) }
        }
    }
}

/// The chat in the theme you picked (the same themes as nanocode, kept on this phone).
struct RootView: View {
    @Environment(ThemeStore.self) private var theme

    var body: some View {
        ZStack {
            theme.bg.ignoresSafeArea()
            ChatScreen()
        }
        .modifier(PatternRotation())
        .modifier(ThemeRotation())
        .preferredColorScheme(theme.scheme)
        .tint(theme.accent)
        // the window too: what the system shows over the app (the gallery, Photos, Files, Share) in the theme's
        // light or dark, not the phone's
        .onAppear { applyWindowStyle() }
        .onChange(of: theme.scheme) { _, _ in applyWindowStyle() }
    }

    private func applyWindowStyle() {
        let style: UIUserInterfaceStyle = theme.scheme == .dark ? .dark : .light
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for w in scene.windows { w.overrideUserInterfaceStyle = style }
        }
    }
}
