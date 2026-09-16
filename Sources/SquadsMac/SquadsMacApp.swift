import AppKit
import SwiftUI

@main
struct SquadsMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            ContentView(session: delegate.session)
                .frame(minWidth: 720, minHeight: 460)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1040, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .toolbar) {
                Button("Reload") {
                    NotificationCenter.default.post(name: .reloadChats, object: nil)
                }
                .keyboardShortcut("r", modifiers: .command)
            }
            CommandMenu("Notifications") { NotificationCommands() }
        }
    }
}

/// The banner's settings, in the menu bar because there is nowhere else: the
/// window is one list and one conversation, and neither is a place for them.
private struct NotificationCommands: View {
    @ObservedObject private var notifier = Notifier.shared

    var body: some View {
        Toggle("Mute", isOn: $notifier.muted)
            .keyboardShortcut("m", modifiers: [.command, .shift])
        Toggle("Hide message text", isOn: $notifier.hidesText)
        Toggle("Groups only when they name you", isOn: $notifier.quietGroups)
        // Only worth asking when there is a choice. The default is the display
        // holding the menu bar, which is the one you are least likely to share.
        if notifier.screens.count > 1 {
            Divider()
            Picker("Show on", selection: $notifier.screen) {
                Text("Main display").tag(String?.none)
                ForEach(notifier.screens, id: \.self) { name in
                    Text(name).tag(String?.some(name))
                }
            }
        }
    }
}

/// Closing the window quits. There is one window and nothing to come back to,
/// and an app left running with no window keeps a `squads-cli watch` child
/// alive that nobody can see.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let session = Session()

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    /// The watch child does not die with its parent, so it is sent a signal
    /// here. This runs for the red button and for ⌘Q alike.
    func applicationWillTerminate(_ notification: Notification) {
        session.stop()
    }
}

extension Notification.Name {
    static let reloadChats = Notification.Name("reloadChats")
}
