import AppKit
import SwiftUI

@main
struct AmpelApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent(store: delegate.store, settings: delegate.settings, updates: delegate.updates)
        } label: {
            MenuBarLabel(store: delegate.store)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuBarLabel: View {
    @ObservedObject var store: SessionStore

    var body: some View {
        Image(nsImage: store.aggregate.menuBarImage)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let settings = AmpelSettings()
    lazy var store = SessionStore(settings: settings)
    let updates = UpdateChecker()
    private var panel: FloatingPanelController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu bar only, no Dock icon (also set via LSUIElement in the bundle).
        NSApp.setActivationPolicy(.accessory)
        NSApp.appearance = settings.appearance.nsAppearance
        store.start()
        updates.start()
        panel = FloatingPanelController(store: store, settings: settings)
    }
}
