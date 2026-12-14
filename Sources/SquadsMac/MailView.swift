import AppKit
import SwiftUI
import WebKit

/// What the sidebar lists while the mail is open: a folder menu over that
/// folder's messages.
struct MailList: View {
    @ObservedObject var mailbox: Mailbox
    let theme: Theme

    var body: some View {
        VStack(spacing: 0) {
            folderMenu
            if mailbox.folder == MailFolder.inbox {
                FocusSwitch(focus: mailbox.focus, theme: theme) { mailbox.choose($0) }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if let error = mailbox.error {
                        Text(error)
                            .font(.system(size: 12))
                            .foregroundStyle(Color(hex: 0xE05561))
                            .textSelection(.enabled)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                    }
                    if mailbox.messages.isEmpty, mailbox.loading {
                        ForEach(0..<8, id: \.self) { _ in Placeholder(theme: theme) }
                    }
                    ForEach(mailbox.messages) { mail in
                        MailRow(mail: mail, selected: mail.id == mailbox.open, theme: theme)
                            .contentShape(Rectangle())
                            .onTapGesture { mailbox.show(mail.id) }
                    }
                }
                .padding(.bottom, 10)
            }
            .scrollContentBackground(.hidden)
        }
    }

    private var folderMenu: some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(mailbox.shownFolders) { folder in
                    Button(folder.name) { mailbox.choose(folder.id) }
                }
            } label: {
                Text(mailbox.folderName)
                    .font(.system(size: 12, weight: .semibold))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .foregroundStyle(theme.text)
            Spacer()
            if mailbox.loading, !mailbox.messages.isEmpty {
                ProgressView().controlSize(.mini)
            }
        }
        .padding(.horizontal, Row.side)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }
}

/// Focused or Other, under the inbox's name.
private struct FocusSwitch: View {
    let focus: MailFocus
    let theme: Theme
    let pick: (MailFocus) -> Void

    var body: some View {
        HStack(spacing: 2) {
            button("Focused", .focused)
            button("Other", .other)
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7).fill(theme.panel.opacity(0.7)))
        .padding(.horizontal, Row.side - 6)
        .padding(.bottom, 6)
    }

    private func button(_ title: String, _ value: MailFocus) -> some View {
        Button { pick(value) } label: {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(focus == value ? theme.text : theme.dim)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .background {
                    if focus == value {
                        RoundedRectangle(cornerRadius: 5).fill(theme.accent.opacity(0.16))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct MailRow: View {
    let mail: Mail
    let selected: Bool
    let theme: Theme

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Avatar(name: mail.fromName, key: mail.fromAddress, theme: theme, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(mail.fromName)
                        .font(.system(size: 13, weight: mail.unread ? .semibold : .regular))
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if mail.hasAttachments {
                        Image(systemName: "paperclip")
                            .font(.system(size: 10))
                            .foregroundStyle(theme.dim)
                    }
                    if let received = mail.received {
                        Text(Mailbox.stamp(received))
                            .font(.system(size: 10.5))
                            .foregroundStyle(theme.dim)
                    }
                }
                HStack(spacing: 4) {
                    if mail.important {
                        Image(systemName: "exclamationmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Color(hex: 0xE05561))
                    }
                    Text(mail.subject.isEmpty ? "(no subject)" : mail.subject)
                        .font(.system(size: 12, weight: mail.unread ? .medium : .regular))
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    // Where the chat list has it, and taking no room when read.
                    if mail.unread {
                        Circle().fill(theme.accent).frame(width: 6, height: 6)
                    }
                }
                Text(mail.preview)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.dim)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, Row.side)
        .padding(.vertical, 7)
        .background(selected ? theme.accent.opacity(0.16) : .clear)
    }
}

/// The message picked in the mail list.
struct MailReader: View {
    @ObservedObject var mailbox: Mailbox
    let theme: Theme

    var body: some View {
        if let mail = mailbox.opened {
            MailMessageView(mail: mail, inline: mailbox.inline[mail.id] ?? [:], theme: theme).id(mail.id)
        } else {
            Text(mailbox.messages.isEmpty ? "" : "No message selected")
                .font(.system(size: 13))
                .foregroundStyle(theme.dim)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct MailMessageView: View {
    let mail: Mail
    let inline: [String: String]
    let theme: Theme

    /// Starts blocked for every message, so a sender cannot tell it was opened.
    @State private var remote = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if MailPage.loadsRemote(mail), !remote {
                HStack {
                    Text("Images from the internet are hidden")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.dim)
                    Spacer()
                    Button("Show images") { remote = true }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(theme.accent)
                }
                .padding(.horizontal, Row.side + 6)
                .padding(.vertical, 6)
                .background(theme.panel.opacity(0.5))
            }
            Divider().overlay(theme.rule)
            MailBody(page: MailPage.page(for: mail, colours: colours, inline: inline), remote: remote)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(mail.subject.isEmpty ? "(no subject)" : mail.subject)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.text)
                    .textSelection(.enabled)
                Spacer(minLength: 12)
                if let link = mail.webLink {
                    Button { NSWorkspace.shared.open(link) } label: {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 13))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.dim)
                    .help("Open in Outlook on the web")
                }
            }
            HStack(alignment: .top, spacing: 10) {
                Avatar(name: mail.fromName, key: mail.fromAddress, theme: theme, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(mail.fromName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.text)
                            .lineLimit(1)
                            .layoutPriority(1)
                        Text(mail.fromAddress)
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.dim)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        if let received = mail.received {
                            Text(received.formatted(date: .abbreviated, time: .shortened))
                                .font(.system(size: 11.5))
                                .foregroundStyle(theme.dim)
                                .fixedSize()
                        }
                    }
                    .textSelection(.enabled)
                    recipients("To", mail.to)
                    recipients("Cc", mail.cc)
                }
            }
        }
        .padding(.horizontal, Row.side + 6)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private func recipients(_ label: String, _ names: [String]) -> some View {
        if !names.isEmpty {
            Text("\(label): \(names.joined(separator: ", "))")
                .font(.system(size: 11.5))
                .foregroundStyle(theme.dim)
                .lineLimit(2)
                .textSelection(.enabled)
        }
    }

    private var colours: MailPage.Colours {
        MailPage.Colours(text: Self.css(theme.text), dim: Self.css(theme.dim), link: Self.css(theme.accent))
    }

    private static func css(_ color: Color) -> String {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return "inherit" }
        let channels = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
        return "#" + channels.map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
    }
}

/// The body of an email, in a web view that runs no script, keeps nothing
/// between messages, and loads nothing from the network unless asked. A link
/// opens in the browser.
private struct MailBody: NSViewRepresentable {
    let page: String
    let remote: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        // Clear, so the page sits on the window's glass like the rest.
        view.setValue(false, forKey: "drawsBackground")
        // Outlook writes most mail at 12pt, which reads larger than the app's 13.
        view.pageZoom = 0.85
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let wanted = Coordinator.Shown(page: page, remote: remote)
        guard context.coordinator.shown != wanted else { return }
        context.coordinator.shown = wanted
        Task { @MainActor in
            let content = view.configuration.userContentController
            content.removeAllContentRuleLists()
            if !remote {
                // Without the blocker, nothing is shown: better blank than a
                // page that reports you opened it.
                guard let blocker = await Self.blocker() else { return }
                content.add(blocker)
            }
            guard context.coordinator.shown == wanted else { return }
            context.coordinator.loading += 1
            view.loadHTMLString(page, baseURL: nil)
        }
    }

    @MainActor private static var compiled: WKContentRuleList?

    @MainActor
    private static func blocker() async -> WKContentRuleList? {
        if let compiled { return compiled }
        let list = try? await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "squads-mail-remote", encodedContentRuleList: MailPage.blockRemote
        )
        compiled = list
        return list
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        struct Shown: Equatable {
            let page: String
            let remote: Bool
        }
        var shown: Shown?
        /// Our own loads of the page, counted because a second can start before
        /// WebKit asks about the first. Anything else, a meta refresh or a form,
        /// the sender started.
        var loading = 0

        func webView(
            _ webView: WKWebView, decidePolicyFor action: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            if action.navigationType == .linkActivated, let url = action.request.url {
                if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                    NSWorkspace.shared.open(url)
                }
                return .cancel
            }
            if loading > 0, action.targetFrame?.isMainFrame == true, action.request.url?.absoluteString == "about:blank" {
                loading -= 1
                return .allow
            }
            // Frames inside the page, like everything else, stay out.
            return .cancel
        }
    }
}
