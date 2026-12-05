import AppKit
import SwiftUI

/// The box at the foot of a conversation. Return sends, Shift-Return makes a
/// new line, and the draft follows the chat it was typed in.
struct Composer: View {
    @ObservedObject var model: Conversation
    let theme: Theme

    @State private var text = ""
    @State private var height: CGFloat = MessageField.line
    @StateObject private var field = Field()

    private var ready: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let answering = model.replying { quote(answering) }
            box
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background {
            RoundedRectangle(cornerRadius: 10)
                .fill(theme.panel.opacity(0.55))
                .overlay {
                    RoundedRectangle(cornerRadius: 10).strokeBorder(theme.rule, lineWidth: 1)
                }
        }
        // The box is taller and wider than the line of text inside it. Without
        // this, a click anywhere else in it lands on nothing and the field
        // never takes focus.
        .contentShape(Rectangle())
        .onTapGesture { field.focus() }
        .padding(.horizontal, Row.side)
        .padding(.bottom, 16)
        .padding(.top, 4)
        .onChange(of: model.chat) { was, now in
            if let was { model.drafts[was] = text }
            text = now.flatMap { model.drafts[$0] } ?? ""
            field.focus()
        }
        .onAppear { text = model.chat.flatMap { model.drafts[$0] } ?? "" }
        .onDisappear { if let chat = model.chat { model.drafts[chat] = text } }
        // Answering is a thing you start from a message, so the caret belongs
        // in the box the moment you do.
        .onChange(of: model.replying?.id) { _, now in
            if now != nil { field.focus() }
        }
    }

    /// What the message being sent will answer. A bar rather than a real quote:
    /// Teams draws the quote itself once the message lands.
    private func quote(_ answering: ReplyTarget) -> some View {
        HStack(alignment: .top, spacing: 7) {
            RoundedRectangle(cornerRadius: 1)
                .fill(theme.accent.opacity(0.7))
                .frame(width: 2)
            VStack(alignment: .leading, spacing: 1) {
                Text(answering.author.isEmpty ? "Unknown" : answering.author)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.accent)
                Text(answering.preview)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.dim)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            Button(action: model.cancelReply) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(theme.dim)
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.plain)
            .help("Cancel reply (⎋)")
        }
        .frame(height: 30)
    }

    private var box: some View {
        HStack(alignment: .bottom, spacing: 10) {
            ZStack(alignment: .topLeading) {
                if text.isEmpty {
                    // Sits exactly where the first typed line will, and stays
                    // there when the box grows.
                    Text("Write a message")
                        .font(.system(size: 13.5))
                        .foregroundStyle(theme.dim)
                        .padding(.leading, MessageField.inset.width)
                        .padding(.top, MessageField.inset.height)
                        .allowsHitTesting(false)
                }
                MessageField(
                    text: $text, height: $height, field: field, theme: theme,
                    send: send, escape: model.cancelReply
                )
                    .frame(height: min(max(height, MessageField.line), 160))
            }

            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 19))
            }
            .buttonStyle(.plain)
            .foregroundStyle(ready ? theme.accent : theme.dim.opacity(0.45))
            .disabled(!ready)
            .help("Send (↩)")
        }
    }

    private func send() {
        let typed = text
        guard !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        text = ""
        Task { await model.send(typed) }
    }
}

/// A handle on the text view, so a click anywhere in the box can focus it.
@MainActor
final class Field: ObservableObject {
    fileprivate weak var view: NSTextView?

    /// Focuses the field and puts the caret after whatever is already typed.
    func focus() {
        guard let view, let window = view.window else { return }
        window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
    }
}

/// A plain-text `NSTextView`, because SwiftUI has no field where Return sends
/// and Shift-Return does not.
private struct MessageField: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    let field: Field
    let theme: Theme
    let send: () -> Void
    /// Escape takes the reply back, which is the only thing the box holds that
    /// you might want out of the way without deleting what you typed.
    let escape: () -> Void

    /// Where the first glyph sits. The placeholder is laid out on the same
    /// numbers, so the two line up.
    static let inset = CGSize(width: 6, height: 4)
    /// One line of text plus that inset.
    static let line: CGFloat = 24

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        guard let view = scroll.documentView as? NSTextView else { return scroll }

        view.delegate = context.coordinator
        view.isRichText = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.font = .systemFont(ofSize: 13.5)
        view.textContainerInset = NSSize(width: Self.inset.width, height: Self.inset.height)
        // The container adds its own gap, which would put the text and the
        // placeholder on different columns.
        view.textContainer?.lineFragmentPadding = 0
        field.view = view
        // The field is the first thing you want when a chat opens.
        Task { @MainActor in field.focus() }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        // A binding kept from the first update goes on reading the value it had
        // then, and the box would stay tall after a long message is sent.
        context.coordinator.text = $text
        context.coordinator.height = $height
        context.coordinator.send = send
        context.coordinator.escape = escape
        guard let view = scroll.documentView as? NSTextView else { return }
        field.view = view
        view.textColor = NSColor(theme.text)
        view.insertionPointColor = NSColor(theme.accent)
        if view.string != text { view.string = text }
        context.coordinator.measure(view)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, height: $height, send: send, escape: escape)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var height: Binding<CGFloat>
        var send: () -> Void
        var escape: () -> Void

        init(
            text: Binding<String>, height: Binding<CGFloat>,
            send: @escaping () -> Void, escape: @escaping () -> Void
        ) {
            self.text = text
            self.height = height
            self.send = send
            self.escape = escape
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            text.wrappedValue = view.string
            measure(view)
        }

        /// Return sends. Shift-Return reaches here as either selector depending
        /// on the key binding in force, so both insert a real newline.
        func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                    view.insertText("\n", replacementRange: view.selectedRange())
                } else {
                    send()
                }
                return true
            case #selector(NSResponder.insertLineBreak(_:)),
                 #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                view.insertText("\n", replacementRange: view.selectedRange())
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                escape()
                return true
            default:
                return false
            }
        }

        /// The box grows with what you type, until the parent caps it.
        func measure(_ view: NSTextView) {
            guard let layout = view.layoutManager, let container = view.textContainer else { return }
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container).height + view.textContainerInset.height * 2
            guard abs(used - height.wrappedValue) > 0.5 else { return }
            // Never inside the layout pass that asked for it.
            Task { @MainActor in self.height.wrappedValue = used }
        }
    }
}
