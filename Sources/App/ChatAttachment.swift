import AVFoundation
import UIKit
import Vision
import UniformTypeIdentifiers

/// Something waiting in the message box (nanocode's #chips): a file, a picture, a video, or a long paste. The model
/// reads text only: a PDF's or text file's text, the text in a picture (read on the phone, Vision), the pasted text.
/// Each is kept (Application Support/chat-files), so it opens again from the chat, in the gallery.
struct ChatAttachment: Identifiable, Equatable {
    enum Kind { case file, picture, video, pasted }
    let id = UUID()
    var kind: Kind
    var name: String
    var doc: AttachedDocument
    var thumbnail: UIImage? = nil
    /// A picture or video as saved for the chat (Application Support/chat-files): it shows in the message.
    var imageFile: String? = nil
    /// A file's or paste's copy (in chat-files), to open it again.
    var stored: String? = nil
    /// A paste: its text, to put back in the box.
    var pasted: String? = nil
    var lines: Int { (pasted ?? "").components(separatedBy: "\n").count }

    static func == (a: ChatAttachment, b: ChatAttachment) -> Bool { a.id == b.id }

    /// A paste this long becomes a file (as the page does past 1500 characters or 25 lines).
    static let pasteChars = 1500
    static let pasteLines = 25

    static func paste(_ text: String) -> ChatAttachment {
        let rel = UUID().uuidString.lowercased() + "/Pasted text.txt"
        let url = folder.appendingPathComponent(rel)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let saved = (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil
        return ChatAttachment(kind: .pasted, name: "Pasted text", doc: AttachedDocument(name: "pasted text", isPDF: false, pages: [text]),
                              stored: saved ? rel : nil, pasted: text)
    }

    /// The folder pictures sent in chats are kept in.
    static let folder: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("chat-files", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    static func image(_ name: String) -> UIImage? { UIImage(contentsOfFile: folder.appendingPathComponent(name).path) }
    static func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    static let videoTypes: Set<String> = ["mov", "mp4", "m4v", "3gp", "avi", "mkv", "webm"]
    static func isVideo(_ name: String) -> Bool { videoTypes.contains((name as NSString).pathExtension.lowercased()) }

    /// A small picture for a sent picture or video (a video's first moments), kept in memory.
    static func thumbnail(_ name: String) -> UIImage? {
        if let t = thumbs.object(forKey: name as NSString) { return t }
        let url = url(name)
        let t: UIImage?
        if isVideo(name) { t = frame(of: url, maxSide: 400) }
        else { t = UIImage(contentsOfFile: url.path)?.scaled(maxSide: 400) }
        if let t { thumbs.setObject(t, forKey: name as NSString) }
        return t
    }
    private static let thumbs = NSCache<NSString, UIImage>()

    /// What an asset's async load gives, waited for (these run off the main thread, or for one small thumbnail).
    private static func wait<T>(_ load: @escaping @Sendable () async throws -> T) -> T? {
        let box = Locked<T?>(nil)
        let done = DispatchSemaphore(value: 0)
        Task.detached { box.set(try? await load()); done.signal() }
        done.wait()
        return box.get()
    }

    /// A video's frame (at `at` of its length), upright.
    static func frame(of url: URL, maxSide: CGFloat, at: Double = 0.1) -> UIImage? {
        let asset = AVURLAsset(url: url)
        let g = AVAssetImageGenerator(asset: asset)
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: maxSide, height: maxSide)
        let length = CMTimeGetSeconds(wait { try await asset.load(.duration) } ?? .invalid)
        let t = CMTime(seconds: length.isFinite ? length * at : 0, preferredTimescale: 600)
        return (try? g.copyCGImage(at: t, actualTime: nil)).map(UIImage.init(cgImage:))
    }

    /// A copy of a file in chat-files (its own folder, its own name), as a path in there.
    static func keep(_ url: URL, name: String? = nil) -> String? {
        let rel = UUID().uuidString.lowercased() + "/" + (name ?? url.lastPathComponent)
        let dest = folder.appendingPathComponent(rel)
        do {
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: dest)
            return rel
        } catch { return nil }
    }

    /// A video: kept as it is, a thumbnail, and for the model its length and size and the text in a few frames.
    /// Call it off the main thread.
    static func video(_ url: URL, name: String?) -> ChatAttachment? {
        let ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension.lowercased()
        let file = UUID().uuidString.lowercased() + "." + ext
        do { try FileManager.default.copyItem(at: url, to: folder.appendingPathComponent(file)) } catch { return nil }
        let saved = folder.appendingPathComponent(file)
        let asset = AVURLAsset(url: saved)
        let seconds = CMTimeGetSeconds(wait { try await asset.load(.duration) } ?? .invalid)
        let size: CGSize? = wait {
            guard let t = try await asset.loadTracks(withMediaType: .video).first else { return nil }
            let (n, tr) = try await t.load(.naturalSize, .preferredTransform)
            let r = n.applying(tr)
            return CGSize(width: abs(r.width), height: abs(r.height))
        } ?? nil
        var seen: [String] = []
        for at in [0.1, 0.5, 0.9] {
            guard let f = frame(of: saved, maxSide: 1280, at: at) else { continue }
            for line in recognizeText(f).components(separatedBy: "\n") where !line.isEmpty && !seen.contains(line) { seen.append(line) }
        }
        let label = name ?? "video"
        var about = "Length \(seconds.isFinite ? Self.clock(seconds) : "unknown")"
        if let size { about += ", \(Int(size.width))×\(Int(size.height))" }
        about += seen.isEmpty ? ". No text seen in it." : ". Text seen in it:\n" + seen.joined(separator: "\n")
        return ChatAttachment(kind: .video, name: label, doc: AttachedDocument(name: label, isPDF: false, pages: [about]),
                              thumbnail: frame(of: saved, maxSide: 160), imageFile: file)
    }

    static func clock(_ s: Double) -> String {
        let t = Int(s.rounded())
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    /// A picture: saved (at most 1600 px), a thumbnail, and the text in it. Call it off the main thread.
    static func picture(_ data: Data, name: String?) -> ChatAttachment? {
        guard let img = UIImage(data: data) else { return nil }
        // on white: a JPEG has no transparency (a see-through PNG would turn black, its dark text unreadable)
        let scaled = img.flattened(maxSide: 1600)
        let file = UUID().uuidString.lowercased() + ".jpg"
        try? scaled.jpegData(compressionQuality: 0.85)?.write(to: folder.appendingPathComponent(file), options: .atomic)
        let text = recognizeText(scaled)
        let label = name ?? "picture"
        return ChatAttachment(kind: .picture, name: label, doc: AttachedDocument(name: label, isPDF: false, pages: [text]),
                              thumbnail: img.scaled(maxSide: 160), imageFile: file)
    }

    /// The text in a picture, read on the phone (Vision), line by line.
    static func recognizeText(_ image: UIImage) -> String {
        guard let cg = image.cgImage else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true          // not only English: č, ć, š, ž, đ…
        try? VNImageRequestHandler(cgImage: cg, orientation: image.cgOrientation).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// A file from Files: a picture, a PDF, or text (code, Markdown, CSV…). Call it off the main thread.
    static func file(_ url: URL) throws -> ChatAttachment {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType ?? UTType(filenameExtension: url.pathExtension)
        if type?.conforms(to: .movie) == true || type?.conforms(to: .video) == true || isVideo(url.lastPathComponent) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let a = video(url, name: url.lastPathComponent) else { throw AttachedDocument.LoadError.unreadable(url.lastPathComponent) }
            return a
        }
        if type?.conforms(to: .image) == true {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url), let a = picture(data, name: url.lastPathComponent) else {
                throw AttachedDocument.LoadError.unreadable(url.lastPathComponent)
            }
            return a
        }
        let doc = try AttachedDocument.load(from: url)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return ChatAttachment(kind: .file, name: doc.name, doc: doc, stored: keep(url))
    }

    /// A file as listed in a sent message: its label, and where its copy is (to open it), in one string.
    static func entry(_ label: String, _ stored: String?) -> String { stored.map { label + "\u{1F}" + $0 } ?? label }
    static func parse(_ entry: String) -> (label: String, url: URL?) {
        let parts = entry.components(separatedBy: "\u{1F}")
        return (parts[0], parts.count > 1 ? url(parts[1]) : nil)
    }

    /// Where it can be opened from (the gallery), if it was kept.
    var openURL: URL? { (imageFile ?? stored).map(Self.url) }

    /// How it goes to the model: a line naming it, then its text.
    var header: String {
        switch kind {
        case .file: return "File: \(name)"
        case .pasted: return "Pasted text (\(lines) lines)"
        case .video: return "Video: \(name) (you can't watch videos; this is what the phone could tell about it)"
        case .picture: return doc.pages.joined().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Picture: \(name) (no text found in it; you can't see pictures, only the text read from them)"
            : "Picture: \(name) (the text in it, read on the phone; you can't see the picture itself)"
        }
    }

    /// Several attachments as one document for the model, each named before its text.
    static func combined(_ list: [ChatAttachment]) -> AttachedDocument {
        if list.count == 1, list[0].kind == .file { return list[0].doc }
        var pages: [String] = []
        for a in list {
            var first = true
            for page in a.doc.pages.isEmpty ? [""] : a.doc.pages {
                pages.append(first ? a.header + "\n\n" + page : page)
                first = false
            }
        }
        return AttachedDocument(name: list.count == 1 ? list[0].name : "\(list.count) attachments", isPDF: list.contains { $0.doc.isPDF }, pages: pages)
    }
}

extension UIImage {
    func scaled(maxSide: CGFloat) -> UIImage {
        let side = max(size.width, size.height)
        guard side > maxSide else { return self }
        let k = maxSide / side
        let s = CGSize(width: (size.width * k).rounded(), height: (size.height * k).rounded())
        let f = UIGraphicsImageRendererFormat(); f.scale = 1
        return UIGraphicsImageRenderer(size: s, format: f).image { _ in draw(in: CGRect(origin: .zero, size: s)) }
    }

    /// Up to `maxSide`, drawn upright on white with no transparency (for a JPEG).
    func flattened(maxSide: CGFloat) -> UIImage {
        let side = max(size.width, size.height)
        let k = side > maxSide ? maxSide / side : 1
        let s = CGSize(width: max(1, (size.width * k).rounded()), height: max(1, (size.height * k).rounded()))
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = true
        return UIGraphicsImageRenderer(size: s, format: f).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: s))
            draw(in: CGRect(origin: .zero, size: s))
        }
    }

    var cgOrientation: CGImagePropertyOrientation {
        switch imageOrientation {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        case .upMirrored: .upMirrored
        case .downMirrored: .downMirrored
        case .leftMirrored: .leftMirrored
        case .rightMirrored: .rightMirrored
        @unknown default: .up
        }
    }
}

import CoreTransferable

/// A video from Photos, as a file: copied out of the picker's temporary place into one of ours (its own folder).
struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { received in
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent(received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: dest)
            return PickedMovie(url: dest)
        }
    }
}
