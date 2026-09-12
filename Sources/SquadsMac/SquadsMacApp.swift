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
