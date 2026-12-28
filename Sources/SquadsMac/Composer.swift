import AppKit
import SwiftUI

/// The box at the foot of a conversation. Return sends, except in a list or a
/// box of code, where ⌘Return does. The draft follows the chat it was typed in,
/// and the up arrow in an empty box edits your last message.
struct Composer: View {
    @ObservedObject var model: Conversation
    let theme: Theme

    @State private var text = RichText()
    @State private var height: CGFloat = MessageField.line
    @StateObject private var field = Field()
    @AppStorage("composerFormatting") private var formatting = true

    @State private var choosing = false

    private var ready: Bool { !text.isEmpty || !model.files.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let editing = model.editing {
                bar("Edit message", editing.preview, help: "Cancel edit (⎋)", close: model.cancel)
            } else if let failed = model.failedEdit, failed.chat == model.chat {
                failure(failed)
            }
            if let answering = model.replying {
                bar(
                    answering.author.isEmpty ? "Unknown" : answering.author, answering.preview,
                    help: "Cancel reply (⎋)", close: model.cancel
                )
            }
            if formatting { FormatBar(field: field, state: field.state, theme: theme) }
            box
            if !model.files.isEmpty { files }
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
        // An edit borrows the box, and what was typed there waits as the draft.
        .onChange(of: Holding(chat: model.chat, edit: model.editing?.id)) { was, now in
            if was.edit == nil, let chat = was.chat { model.drafts[chat] = text }
            text = held
            field.view?.moveOn()
            // Once the new text is in the view, so the caret lands after it.
            Task { @MainActor in field.focus() }
        }
        .onAppear { text = held }
        .onReceive(model.dropped, perform: add)
        .onDisappear {
            if model.editing != nil {
                model.holdEdit(text)
            } else if let chat = model.chat {
                model.drafts[chat] = text
            }
        }
        // Answering is a thing you start from a message, so the caret belongs
        // in the box the moment you do.
        .onChange(of: model.replying?.id) { _, now in
            if now != nil { field.focus() }
        }
    }

    /// What the box is for: a chat's next message, or an edit in that chat.
    private struct Holding: Equatable {
        let chat: Chat.ID?
        let edit: Message.ID?
    }

    /// What the box should hold on arriving at a chat or an edit.
    private var held: RichText {
        model.editing?.text ?? model.chat.flatMap { model.drafts[$0] } ?? RichText()
    }

    private func failure(_ failed: FailedEdit) -> some View {
        HStack(spacing: 8) {
            Text("Edit not saved: \(failed.reason)")
                .font(.system(size: 11))
                .foregroundStyle(Color(hex: 0xE05561))
                .lineLimit(2)
                .help(failed.reason)
            Spacer(minLength: 4)
            Button("Edit again", action: model.retryEdit)
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme.accent)
            cross("Dismiss", action: model.dismissFailedEdit)
        }
    }

    private func cross(_ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(theme.dim)
                .frame(width: 16, height: 16)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// The message being answered or edited. A bar rather than a real quote:
    /// Teams draws the quote itself once a reply lands.
    private func bar(
        _ title: String, _ preview: String, help: String, close: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .top, spacing: 7) {
            RoundedRectangle(cornerRadius: 1)
                .fill(theme.accent.opacity(0.7))
                .frame(width: 2)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.accent)
                Text(preview)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.dim)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 4)
            cross(help, action: close)
        }
        .frame(height: 30)
    }

    /// The files that go along, under the words as in a sent message.
    private var files: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(model.files) { file in
                HStack(spacing: 4) {
                    AttachmentView(file: file, download: nil, theme: theme, help: "Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: file.source)])
                    }
                    cross("Remove file") { model.detach(file.id) }
                }
            }
        }
        .padding(.leading, MessageField.inset.width)
    }

    private var box: some View {
        HStack(alignment: .bottom, spacing: 10) {
            ZStack(alignment: .topLeading) {
                if text == RichText() {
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
                    send: send, escape: model.cancel, editLast: model.editLast,
                    takesFiles: model.takesFiles, attach: model.attach
                )
                    .frame(height: min(max(height, MessageField.line), 240))
                    .modifier(LinkPopover(field: field, state: field.state, active: !formatting, atWords: true))
            }

            if model.takesFiles {
                Button { choosing = true } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 13))
                        .frame(width: 20, height: MessageField.line)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(theme.dim)
                .help("Attach files")
                .fileImporter(
                    isPresented: $choosing, allowedContentTypes: [.item], allowsMultipleSelection: true
                ) { picked in
                    if case .success(let urls) = picked { add(urls) }
                }
            }

            Button { formatting.toggle() } label: {
                Image(systemName: "textformat")
                    .font(.system(size: 13))
                    .frame(width: 20, height: MessageField.line)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(formatting ? theme.accent : theme.dim)
            .help(formatting ? "Hide formatting" : "Show formatting")

            Button(action: send) {
                Image(systemName: model.editing == nil ? "arrow.up.circle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 19))
                    // As tall as a line, so it centres on the last one typed.
                    .frame(height: MessageField.line)
            }
            .buttonStyle(.plain)
            .foregroundStyle(ready ? theme.accent : theme.dim.opacity(0.45))
            .disabled(!ready)
            .help(model.editing == nil ? "Send (↩ or ⌘↩)" : "Save (↩ or ⌘↩)")
        }
    }

    private func add(_ files: [URL]) {
        // The file panel offers packages, an app say, which are folders.
        let whole = files.filter { !$0.hasDirectoryPath }
        if whole.count < files.count { NSSound.beep() }
        Task { await field.view?.add(whole.map(OutgoingPicture.Source.file)) }
    }

    private func send() {
        let typed = text
        guard ready else { return }
        // Saving gives the draft back, so the box is not emptied here.
        guard model.editing == nil else {
            Task { await model.saveEdit(typed) }
            return
        }
        text = RichText()
        Task { await model.send(typed) }
    }
}

/// A handle on the text view, so a click anywhere in the box can focus it, and
/// the buttons can reach it.
@MainActor
final class Field: ObservableObject {
    fileprivate(set) weak var view: RichTextView?
    /// Followed by the buttons alone. The view fills it in once it exists.
    let state = RichState()

    /// Focuses the field and puts the caret after whatever is already typed.
    func focus() {
        guard let view, let window = view.window else { return }
        window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
    }
}

/// The formatting buttons above the box.
private struct FormatBar: View {
    let field: Field
    @ObservedObject var state: RichState
    let theme: Theme

    var body: some View {
        HStack(spacing: 2) {
            button("bold", "Bold (⌘B)", on: state.format.bold) { $0.toggle(\.bold) }
            button("italic", "Italic (⌘I)", on: state.format.italic) { $0.toggle(\.italic) }
            button("underline", "Underline (⌘U)", on: state.format.underline) { $0.toggle(\.underline) }
            button("strikethrough", "Strikethrough (⇧⌘X)", on: state.format.strike) { $0.toggle(\.strike) }
            button("link", "Link (⌘K)", on: state.format.link != nil) { $0.startLink() }
                .modifier(LinkPopover(field: field, state: state))
            divider
            button("list.bullet", "Bulleted list", on: state.block.kind == .bullet) { $0.toggle(.bullet) }
            button("list.number", "Numbered list", on: numbered) { $0.toggle(.numbered(1)) }
            button("text.quote", "Quote", on: state.block.quote > 0) { $0.toggleQuote() }
            divider
            button("chevron.left.forwardslash.chevron.right", "Code (⌘E)", on: state.format.code) {
                $0.toggle(\.code)
            }
            button("curlybraces", "Code block", on: state.block.isCode) {
                $0.toggle(.newCode)
            }
            Spacer(minLength: 0)
        }
    }

    private var numbered: Bool { if case .numbered = state.block.kind { true } else { false } }

    private var divider: some View {
        Rectangle().fill(theme.rule).frame(width: 1, height: 14).padding(.horizontal, 4)
    }

    private func button(
        _ symbol: String, _ help: String, on: Bool, _ act: @escaping (RichTextView) -> Void
    ) -> some View {
        Button { if let view = field.view { act(view) } } label: {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(on ? theme.accent : theme.dim)
                .frame(width: 24, height: 20)
                .background {
                    if on { RoundedRectangle(cornerRadius: 5).fill(theme.accent.opacity(0.16)) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Where the address of a link is typed. It opens from the link button, or from
/// the words themselves when ⌘K is pressed with the buttons hidden.
private struct LinkPopover: ViewModifier {
    let field: Field
    @ObservedObject var state: RichState
    /// Off for the one of the two places that is not in use.
    var active = true
    var atWords = false
    @State private var address = ""

    func body(content: Content) -> some View {
        content.popover(
            isPresented: Binding(
                get: { active && state.linking != nil },
                set: { if !$0, active, state.linking != nil { field.view?.cancelLink() } }
            ),
            attachmentAnchor: .rect(atWords ? .rect(state.linkPlace) : .bounds),
            arrowEdge: .top
        ) {
            HStack(spacing: 8) {
                TextField("Paste or type a link", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 260)
                    .onSubmit { field.view?.finishLink(address) }
                Button("Apply") { field.view?.finishLink(address) }
                if state.linking?.isEmpty == false {
                    Button("Remove") { field.view?.finishLink("") }
                }
            }
            .padding(12)
            .onAppear { address = state.linking ?? "" }
        }
    }
}

/// A text view in SwiftUI, because it has no field where Return sends and
/// Shift-Return does not.
private struct MessageField: NSViewRepresentable {
    @Binding var text: RichText
    @Binding var height: CGFloat
    let field: Field
    let theme: Theme
    let send: () -> Void
    /// Escape takes the reply or the edit back.
    let escape: () -> Void
    /// The up arrow in an empty box. False leaves the key to the text view.
    let editLast: () -> Bool
    let takesFiles: Bool
    let attach: ([URL]) -> Void

    /// Where the first glyph sits. The placeholder is laid out on the same
    /// numbers, so the two line up.
    static let inset = CGSize(width: 6, height: 4)
    /// One line of text plus that inset.
    static let line: CGFloat = 24

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false

        let view = RichTextView(state: field.state)
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.delegate = context.coordinator
        view.isRichText = true
        view.importsGraphics = false
        view.usesFontPanel = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: Self.inset.width, height: Self.inset.height)
        view.restyle(theme)
        scroll.documentView = view
        field.view = view
        // The field is the first thing you want when a chat opens.
        Task { @MainActor in field.focus() }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        // A binding kept from the first update goes on reading the value it had
        // then, and the box would stay tall after a long message is sent.
        let coordinator = context.coordinator
        coordinator.text = $text
        coordinator.height = $height
        coordinator.send = send
        coordinator.escape = escape
        coordinator.editLast = editLast
        guard let view = scroll.documentView as? RichTextView else { return }
        field.view = view
        view.submit = send
        view.takesFiles = takesFiles
        view.attach = attach
        view.restyle(theme)
        // Only what came from outside: the view already holds what was typed.
        if text != coordinator.shown {
            coordinator.shown = text
            view.load(text)
        }
        coordinator.measure(view)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, height: $height, send: send, escape: escape, editLast: editLast)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<RichText>
        var height: Binding<CGFloat>
        var send: () -> Void
        var escape: () -> Void
        var editLast: () -> Bool
        /// What the view holds, as last told to or by it.
        var shown = RichText()
        /// Its own, so emptying it for the next message leaves the window's alone.
        private let undo = UndoManager()

        init(
            text: Binding<RichText>, height: Binding<CGFloat>,
            send: @escaping () -> Void, escape: @escaping () -> Void,
            editLast: @escaping () -> Bool
        ) {
            self.text = text
            self.height = height
            self.send = send
            self.escape = escape
            self.editLast = editLast
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? RichTextView else { return }
            shown = view.content
            text.wrappedValue = shown
            measure(view)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            (notification.object as? RichTextView)?.follow()
        }

        /// Return sends, or goes on with a list or code. Shift-Return reaches here as either selector depending
        /// on the key binding in force, so both insert a real newline.
        func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let view = view as? RichTextView else { return false }
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                    view.breakLine()
                } else if !view.continueBlock() {
                    send()
                }
                return true
            case #selector(NSResponder.insertLineBreak(_:)),
                 #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                view.breakLine()
                return true
            case #selector(NSResponder.insertTab(_:)):
                return view.indent(1)
            case #selector(NSResponder.insertBacktab(_:)):
                return view.indent(-1)
            case #selector(NSResponder.cancelOperation(_:)):
                escape()
                return true
            case #selector(NSResponder.moveUp(_:)):
                return view.content == RichText() && editLast()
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
