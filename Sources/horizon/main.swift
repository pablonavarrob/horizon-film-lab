import AppKit
import SwiftUI

// Handle headless work before creating windows or reading app preferences.
if case .editor(let folder) = runCLI() {
    MainActor.assumeIsolated { startEditor(opening: folder) }
}

@MainActor
private func startEditor(opening folder: URL?) {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let delegate = EditorDelegate()
    app.delegate = delegate
    let store = delegate.store
    store.restoreGlobals()

    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1240, height: 820),
        styleMask: [.titled, .closable, .miniaturizable, .resizable],
        backing: .buffered, defer: false)
    window.title = "Horizon — Digital Minilab"
    // Closing the window also keeps the current roll available for a Dock reopen.
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: ContentView(store: store))
    window.center()
    window.makeKeyAndOrderFront(nil)
    delegate.window = window

    app.mainMenu = delegate.menus.build()
    installKeyMonitor(store)
    if let folder { store.accept(folder) }
    app.activate(ignoringOtherApps: true)
    // AppKit's delegates and menu targets are weak.
    withExtendedLifetime(delegate) { app.run() }
}

/// Reuse the same window and roll when reopening from the Dock. Ordering a
/// minimized window front does not restore it: it must be deminiaturized first.
/// Other visible panels must not prevent the main window from coming back.
@MainActor
final class EditorDelegate: NSObject, NSApplicationDelegate {
    let store = RollStore()
    lazy var menus = AppMenus(store: store)
    var window: NSWindow?

    func applicationDidResignActive(_ notification: Notification) {
        // A key-up event may go to another app if the user switches while holding B.
        store.showBefore = false
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !store.flushEdits() else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Some edits could not be saved."
        alert.informativeText = store.displayedStatus
        alert.addButton(withTitle: "Keep Editing")
        alert.addButton(withTitle: "Quit Without Saving")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ a: NSApplication,
                                       hasVisibleWindows _: Bool) -> Bool {
        guard let w = window else { return true }
        if w.isMiniaturized { w.deminiaturize(nil) }
        if let dialog = a.modalWindow ?? w.attachedSheet {
            // Keep an open import/export dialog in control of keyboard input.
            w.orderFront(nil)
            dialog.makeKeyAndOrderFront(nil)
        } else {
            w.makeKeyAndOrderFront(nil)
        }
        a.activate(ignoringOtherApps: true)
        return false // The existing window has handled the reopen request.
    }
}
