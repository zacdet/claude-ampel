import AmpelCore
import AppKit
import Combine
import SwiftUI

/// Small borderless panel that floats above all apps, on every Space and
/// over full-screen apps, without stealing focus.
final class FloatingPanelController {
    private let panel: NSPanel
    private let hosting: NSHostingView<PanelContent>
    private var cancellables = Set<AnyCancellable>()

    init(store: SessionStore, settings: AmpelSettings) {
        hosting = NSHostingView(rootView: PanelContent(store: store, settings: settings))
        // Only report the content size; the default also pushes min/max size
        // constraints into the window, which made every per-second timer
        // update re-lay out the whole window (~6 % CPU).
        hosting.sizingOptions = [.intrinsicContentSize]
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 160, height: 30),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.contentView = hosting
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false   // the shadow drew a dark outline around the glass
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false

        let restored = panel.setFrameUsingName("AmpelPanel")
        // A saved position may belong to a monitor that is no longer connected.
        let onScreen = NSScreen.screens.contains { $0.visibleFrame.intersects(panel.frame) }
        if !restored || !onScreen, let screen = NSScreen.main {
            let visible = screen.visibleFrame
            panel.setFrameTopLeftPoint(NSPoint(x: visible.maxX - 220, y: visible.maxY - 12))
        }
        panel.setFrameAutosaveName("AmpelPanel")

        settings.$panelLocked
            .receive(on: RunLoop.main)
            .sink { [weak self] locked in
                self?.panel.isMovable = !locked
                self?.panel.isMovableByWindowBackground = !locked
            }
            .store(in: &cancellables)

        Publishers.CombineLatest3(settings.$panelEnabled, settings.$panelMode, store.$aggregate)
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled, mode, aggregate in
                self?.update(enabled: enabled, mode: mode, aggregate: aggregate)
            }
            .store(in: &cancellables)


        // Text size and showing or hiding names/times/folders change the panel size.
        Publishers.CombineLatest4(settings.$panelShowsNames, settings.$panelShowsTimes,
                                  settings.$panelShowsFolder, settings.$panelFontSize)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.fitToContent() } }
            .store(in: &cancellables)

        store.$sessions
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                // Let SwiftUI lay out the new rows first, then fit the panel.
                DispatchQueue.main.async { self?.fitToContent() }
            }
            .store(in: &cancellables)
    }

    private func update(enabled: Bool, mode: PanelMode, aggregate: Light) {
        let visible = enabled && (mode == .always || aggregate != .idle)
        if visible {
            fitToContent()
            panel.orderFrontRegardless()
        } else {
            panel.orderOut(nil)
        }
    }

    /// Resizes the panel to its content while keeping the top-left corner in place.
    private func fitToContent() {
        let size = hosting.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        if size != panel.frame.size {
            let topLeft = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
            panel.setContentSize(size)
            panel.setFrameTopLeftPoint(topLeft)
        }
        keepOnScreen()
    }

    /// Growing content or a position saved on another display must not leave
    /// the panel partly off screen.
    private func keepOnScreen() {
        guard let visible = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
        var frame = panel.frame
        if frame.maxX > visible.maxX { frame.origin.x = visible.maxX - frame.width - 8 }
        if frame.minX < visible.minX { frame.origin.x = visible.minX + 8 }
        if frame.minY < visible.minY { frame.origin.y = visible.minY + 8 }
        if frame != panel.frame { panel.setFrame(frame, display: true) }
    }
}
