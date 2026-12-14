import QuickLook
import SwiftUI
import UIKit

/// The gallery: the system's viewer (Quick Look) over everything sent in this chat, pictures, videos and files,
/// starting at the one tapped. Swipe between them, pinch to zoom, videos play, share from the corner; swipe down
/// to close.
@MainActor
final class MediaGallery: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
    private static var shown: MediaGallery?
    private let items: [Item]

    /// One thing in the gallery: where it is and what it's called at the top.
    final class Item: NSObject, QLPreviewItem {
        let url: URL
        let title: String
        init(_ url: URL, _ title: String) { self.url = url; self.title = title }
        var previewItemURL: URL? { url }
        var previewItemTitle: String? { title }
    }

    private init(_ items: [Item]) { self.items = items }

    /// Titles for a list of attachments: files by name, pictures and videos numbered ("Picture 2", "Video 1").
    static func items(_ list: [(url: URL, label: String?)]) -> [Item] {
        var pictures = 0, videos = 0
        return list.map { e in
            if let label = e.label { return Item(e.url, label) }
            if ChatAttachment.isVideo(e.url.lastPathComponent) { videos += 1; return Item(e.url, "Video \(videos)") }
            pictures += 1
            return Item(e.url, "Picture \(pictures)")
        }
    }

    static func show(_ all: [Item], at url: URL) {
        let list = all.filter { FileManager.default.fileExists(atPath: $0.url.path) }
        guard !list.isEmpty, let top = topController() else { return }
        let g = MediaGallery(list)
        shown = g
        let c = QLPreviewController()
        c.dataSource = g
        c.delegate = g
        c.overrideUserInterfaceStyle = .dark
        c.currentPreviewItemIndex = list.firstIndex { $0.url == url } ?? 0
        top.present(c, animated: true)
    }

    private static func topController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        var c = scene?.windows.first { $0.isKeyWindow }?.rootViewController
        while let p = c?.presentedViewController { c = p }
        return c
    }

    nonisolated func numberOfPreviewItems(in controller: QLPreviewController) -> Int { MainActor.assumeIsolated { items.count } }
    nonisolated func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
        MainActor.assumeIsolated { items[index] }
    }
    nonisolated func previewControllerDidDismiss(_ controller: QLPreviewController) {
        MainActor.assumeIsolated { MediaGallery.shown = nil }
    }
}

/// Opening something sent in the chat: the chat screen fills it in with the chat's whole gallery.
private struct OpenAttachmentKey: EnvironmentKey {
    static let defaultValue: (URL) -> Void = { url in
        MainActor.assumeIsolated { MediaGallery.show(MediaGallery.items([(url, nil)]), at: url) }
    }
}
extension EnvironmentValues {
    var openAttachment: (URL) -> Void {
        get { self[OpenAttachmentKey.self] }
        set { self[OpenAttachmentKey.self] = newValue }
    }
}

/// A picture's or video's small picture, made off the main thread (a video's frame takes a moment).
struct MediaThumb: View {
    @Environment(ThemeStore.self) private var theme
    let name: String
    var fill = false
    @State private var image: UIImage?

    var body: some View {
        let p = theme.palette
        ZStack {
            if let image {
                if fill { Image(uiImage: image).resizable().scaledToFill() } else { Image(uiImage: image).resizable().scaledToFit() }
            } else {
                p.panel.color.frame(minWidth: 80, minHeight: 60)
            }
            if ChatAttachment.isVideo(name) {
                Image(systemName: "play.fill").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(.black.opacity(0.45), in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.35)))
            }
        }
        .task(id: name) {
            if image != nil { return }
            let n = name
            image = await Task.detached(priority: .userInitiated) { ChatAttachment.thumbnail(n) }.value
        }
    }
}

/// A question's attachments, as nanocode shows them: the files by name, then the pictures and videos. Each opens
/// in the gallery.
struct SentAttachments: View {
    @Environment(ThemeStore.self) private var theme
    @Environment(\.openAttachment) private var open
    let images: [String]
    let files: [String]

    var body: some View {
        let p = theme.palette, m = ChatMetrics(theme: theme)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(files, id: \.self) { f in
                let e = ChatAttachment.parse(f)
                Button { if let u = e.url { open(u) } } label: {
                    HStack(spacing: 5) {
                        Icon("paperclip", size: 12, color: p.builtin.color)
                        Text(e.label).font(theme.font(m.body * 0.9)).foregroundStyle(p.builtin.color).lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .underline(e.url != nil, color: p.builtin.alpha(0.35).color)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(e.url == nil)
                .padding(.top, 4).frame(maxWidth: .infinity, alignment: .leading)
            }
            if !images.isEmpty {
                // one: as it is (up to 220×180); more: a row of squares
                if images.count == 1 {
                    tile(images[0]).frame(maxWidth: 220, maxHeight: 180).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(88), spacing: 6), count: min(images.count, 3)),
                              alignment: .leading, spacing: 6) {
                        ForEach(images, id: \.self) { n in tile(n, side: 88) }
                    }
                    .padding(.top, 8)
                }
            }
        }
    }

    /// One picture or video: as it is, or (`side`) filling a square.
    private func tile(_ name: String, side: CGFloat? = nil) -> some View {
        let p = theme.palette
        return Button { open(ChatAttachment.url(name)) } label: {
            MediaThumb(name: name, fill: side != nil)
                .frame(width: side, height: side)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.bubbleBorder.color))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
    }
}
