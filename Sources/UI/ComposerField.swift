import SwiftUI
import UIKit

/// The message box's text: a UITextView, so a paste is seen before it lands. A long one (nanocode's 1500 characters
/// or 25 lines) never goes into the box: it becomes a "Pasted text" chip, however big (a huge paste in the box
/// would freeze it). A picture on the clipboard pastes as an attachment. It grows from one line to `maxLines`,
/// then scrolls.
struct ComposerField: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    var font: UIFont
    var color: UIColor
    var tint: UIColor
    var maxLines = 8
    /// A paste: true if it was taken (as a chip), false to paste it into the box as usual.
    var longPaste: (String) -> Bool
    var pasteImage: (UIImage) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PasteTextView {
        let v = PasteTextView()
        v.delegate = context.coordinator
        v.backgroundColor = .clear
        v.textContainerInset = .zero
        v.textContainer.lineFragmentPadding = 0
        v.isScrollEnabled = false
        v.keyboardDismissMode = .interactive
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentHuggingPriority(.defaultHigh, for: .vertical)
        apply(v, context.coordinator)
        return v
    }

    func updateUIView(_ v: PasteTextView, context: Context) {
        context.coordinator.parent = self
        apply(v, context.coordinator)
        if v.text != text {
            v.text = text
            v.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        }
        // focus asked for from outside (the sidebar opening, a tap on a suggestion): only when it changes, and as
        // it is when the main queue gets to it
        let c = context.coordinator
        guard c.lastFocused != focused else { return }
        c.lastFocused = focused
        DispatchQueue.main.async { [weak v] in
            guard let v, c.parent.focused == focused else { return }
            if focused, !v.isFirstResponder, v.window != nil { v.becomeFirstResponder() }
            else if !focused, v.isFirstResponder { v.resignFirstResponder() }
        }
    }

    private func apply(_ v: PasteTextView, _ c: Coordinator) {
        if v.font != font { v.font = font }
        v.textColor = color
        v.tintColor = tint
        v.onLongPaste = { [weak c] s in c?.parent.longPaste(s) ?? false }
        v.onPasteImage = { [weak c] img in c?.parent.pasteImage(img) }
    }

    /// One line to `maxLines` high, the width it's given.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView v: PasteTextView, context: Context) -> CGSize? {
        let width = proposal.width ?? UIScreen.main.bounds.width - 48
        let line = font.lineHeight
        let fitting = v.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let maxH = (line * CGFloat(maxLines)).rounded(.up)
        let h = min(max(fitting, line.rounded(.up)), maxH)
        let scroll = fitting > maxH + 0.5
        if v.isScrollEnabled != scroll {
            DispatchQueue.main.async { v.isScrollEnabled = scroll }
        }
        return CGSize(width: width, height: h)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ComposerField
        var lastFocused = false
        init(_ p: ComposerField) { parent = p }

        func textViewDidChange(_ v: UITextView) {
            if parent.text != v.text { parent.text = v.text }
            v.invalidateIntrinsicContentSize()
        }
        func textViewDidBeginEditing(_ v: UITextView) {
            lastFocused = true; if !parent.focused { parent.focused = true }
        }
        func textViewDidEndEditing(_ v: UITextView) { lastFocused = false; if parent.focused { parent.focused = false } }
    }
}

/// A text view whose paste can be taken over.
final class PasteTextView: UITextView {
    var onLongPaste: ((String) -> Bool)?
    var onPasteImage: ((UIImage) -> Void)?

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), UIPasteboard.general.hasImages { return true }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        let board = UIPasteboard.general
        if !board.hasStrings, board.hasImages, let img = board.image {
            onPasteImage?(img)
            return
        }
        if let s = board.string, onLongPaste?(s) == true { return }
        super.paste(sender)
    }
}

extension ThemeStore {
    /// The theme's font (its family, at its scale) for UIKit.
    func uiFont(_ px: CGFloat, _ weight: UIFont.Weight = .regular) -> UIFont {
        let base = UIFont.systemFont(ofSize: px * scale, weight: weight)
        let design: UIFontDescriptor.SystemDesign = spec.font == "sans" ? .default : spec.font == "serif" ? .serif : .monospaced
        return base.fontDescriptor.withDesign(design).map { UIFont(descriptor: $0, size: px * scale) } ?? base
    }
}
