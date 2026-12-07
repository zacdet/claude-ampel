import AmpelCore
import AppKit
import SwiftUI

extension Light {
    var color: Color { Color(nsColor: nsColor) }

    var nsColor: NSColor {
        switch self {
        case .idle: .systemGray
        case .done: .systemGreen
        case .working: .systemYellow
        case .needsInput: .systemRed
        }
    }

    var label: String {
        switch self {
        case .idle: "idle"
        case .done: "done"
        case .working: "working"
        case .needsInput: "needs input"
        }
    }

    /// Coloured dot for the menu bar. Not a template image, so macOS keeps the colour.
    var menuBarImage: NSImage {
        let size = NSSize(width: 14, height: 14)
        let image = NSImage(size: size, flipped: false) { rect in
            let dot = rect.insetBy(dx: 1.5, dy: 1.5)
            self.nsColor.setFill()
            NSBezierPath(ovalIn: dot).fill()
            NSColor.black.withAlphaComponent(0.25).setStroke()
            let ring = NSBezierPath(ovalIn: dot)
            ring.lineWidth = 0.75
            ring.stroke()
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "Claude Ampel: \(label)"
        return image
    }
}

extension Origin {
    var label: String {
        switch self {
        case .app: "App"
        case .terminal: "Terminal"
        }
    }
}

/// "dev@buildbox.example.com" -> "buildbox"
func shortHostName(_ host: String) -> String {
    let withoutUser = host.split(separator: "@").last.map(String.init) ?? host
    // An IP address stays whole ("10.0.0.5", not "10").
    if withoutUser.allSatisfy({ $0.isNumber || $0 == "." }) { return withoutUser }
    return withoutUser.split(separator: ".").first.map(String.init) ?? withoutUser
}

extension SessionSnapshot {
    /// Last path component of the folder the session was started in.
    var folderName: String? {
        guard let cwd, !cwd.isEmpty else { return nil }
        return URL(fileURLWithPath: cwd).lastPathComponent
    }

    var originLabel: String {
        guard let host else { return origin.label }
        return "\(origin.label) · \(shortHostName(host))"
    }
}

extension SessionSnapshot {
    var clickHint: String {
        switch JumpTarget.for(self) {
        case .claudeApp: "Click opens the chat in Claude"
        case .localProcess: "Click opens the terminal or its chat"
        case .none: "Click marks it as seen"
        }
    }
}

/// Time in the current state, e.g. "2:14" or "1:05:09". Redrawn once per
/// second via TimelineView; SwiftUI's `.timer` text style re-renders the
/// window every display frame, which cost several percent CPU.
struct StateTimer: View {
    let since: Int64
    var style: AnyShapeStyle = AnyShapeStyle(.secondary)
    var font: Font = .caption

    var body: some View {
        // Fixed width (room for "0:00:00"), so a growing time doesn't push
        // the other columns around.
        Text(verbatim: "0:00:00")
            .font(font.monospacedDigit())
            .hidden()
            .overlay(alignment: .trailing) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(Self.format(context.date.timeIntervalSince1970 - TimeInterval(since) / 1000))
                        .font(font.monospacedDigit())
                        .foregroundStyle(style)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .help("Time in this state")
    }

    static func format(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600, m = total / 60 % 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

struct LED: View {
    let light: Light
    var size: CGFloat = 10

    // No pulsing animation: a repeat-forever animation re-lays out the hosting
    // window on every display frame (~8 % CPU). The state timer shows activity.
    var body: some View {
        Circle()
            .fill(light.color)
            .frame(width: size, height: size)
            .shadow(color: light == .idle ? .clear : light.color.opacity(0.8), radius: size / 3)
            .help(light.label)
    }
}

struct SessionRow: View {
    let session: SessionSnapshot
    var compact = false
    var showsTitle = true
    var showsTimer = true
    var showsFolder = false
    /// Levels below a parent session shown in the same list.
    var indent = 0
    /// Panel text size relative to the standard 12 pt.
    var scale: CGFloat = 1
    let onSelect: () -> Void
    @State private var hovering = false

    /// In the floating panel the text sits on (possibly see-through) glass over
    /// any window. Hierarchical styles turn vibrant there and fade on light
    /// backgrounds, so the panel uses solid label colours instead.
    private var titleStyle: AnyShapeStyle {
        if compact { return AnyShapeStyle(Color(nsColor: .labelColor)) }
        return session.light == .idle ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)
    }

    private var detailStyle: AnyShapeStyle {
        // Solid too: any transparency here vanishes on light backgrounds.
        compact ? AnyShapeStyle(Color(nsColor: .labelColor)) : AnyShapeStyle(.secondary)
    }

    var body: some View {
        // The indent comes out of the first text column, so the columns
        // after it stay aligned.
        let indentWidth = CGFloat(indent) * 14 * scale
        let detailFont: Font = compact ? .system(size: 10 * scale) : .caption
        Button(action: onSelect) {
            HStack(spacing: 8) {
                LED(light: session.light, size: 10 * scale)
                    .padding(.leading, indentWidth)
                if showsTitle {
                    Text(session.title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(titleStyle)
                        .frame(maxWidth: compact ? 180 * scale - indentWidth : .infinity, alignment: .leading)
                }
                if showsFolder, let folder = session.folderName, folder != session.title || !showsTitle {
                    Text(folder)
                        .font(detailFont)
                        .foregroundStyle(detailStyle)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 120 * scale - (showsTitle ? 0 : indentWidth), alignment: .leading)
                }
                if showsTimer, session.light != .idle {
                    StateTimer(since: session.stateSince, style: detailStyle, font: detailFont)
                }
                if !compact {
                    Text(session.originLabel)
                        .font(.caption2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, compact ? 2 : 4)
            .padding(.horizontal, 6)
            .background(hovering ? Color.primary.opacity(0.08) : .clear,
                        in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("\(session.light.label) · \(session.host ?? "this Mac") · \(session.clickHint)")
    }
}

/// Dropdown content of the menu bar item.
struct MenuContent: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var settings: AmpelSettings
    @ObservedObject var updates: UpdateChecker

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Claude Ampel").font(.headline)
                Spacer()
                if store.sessions.contains(where: { $0.light == .done }) {
                    Button("Mark all seen") { store.markAllSeen() }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }

            if let update = updates.available {
                Link(destination: update.url) {
                    Label("Update \(update.version) available", systemImage: "arrow.down.circle")
                }
                .font(.caption)
                .foregroundStyle(.red)
                .help("Opens the release page. To update: git pull, then scripts/build-app.sh --install")
            }

            ForEach(store.hostErrors.keys.sorted(), id: \.self) { host in
                Label("\(shortHostName(host)): \(store.hostErrors[host] ?? "")",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if store.sessions.isEmpty {
                Text("No Claude sessions running")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(store.sessions) { session in
                            SessionRow(session: session, indent: session.depth) { store.open(session) }
                        }
                    }
                }
                .frame(maxHeight: 360)
                .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            Toggle("Floating panel", isOn: $settings.panelEnabled)
            VStack(alignment: .leading, spacing: 4) {
                SettingSlider(symbol: "textformat.size", help: "Text size",
                              value: $settings.panelFontSize, range: 9...20, standard: 12, step: 1,
                              format: { "\(Int($0)) pt" })
                SettingSlider(symbol: "textformat", help: "Opacity of text and lights",
                              value: $settings.panelTextOpacity, range: 0.3...1, standard: 1)
                SettingSlider(symbol: "rectangle.fill", help: "Opacity of the background",
                              value: $settings.panelOpacity, range: 0...1, standard: 0.92)
                Picker("Show", selection: $settings.panelMode) {
                    ForEach(PanelMode.allCases) { Text($0.label).tag($0) }
                }
                .fixedSize()
                Toggle("Session names", isOn: $settings.panelShowsNames)
                Toggle("Session time", isOn: $settings.panelShowsTimes)
                Toggle("Folder", isOn: $settings.panelShowsFolder)
                    .help("Folder the session was started in")
                Toggle("Lock panel", isOn: $settings.panelLocked)
                    .help("Don't move the panel or enlarge it on hover")
            }
            .padding(.leading, 20)
            .disabled(!settings.panelEnabled)   // greyed out, values kept
            HStack {
                Toggle("Sound on red", isOn: $settings.soundOnRed)
                Spacer()
                Picker("", selection: $settings.redSound) {
                    ForEach(RedSound.choices, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .disabled(!settings.soundOnRed)
                .help("Choose a sound (plays a preview)")
            }
            HostSettings(settings: settings)
            Picker("Appearance", selection: $settings.appearance) {
                ForEach(AppearanceMode.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle("Launch at login", isOn: Binding(
                get: { settings.launchAtLogin },
                set: { settings.setLaunchAtLogin($0) }))

            Divider()

            HStack {
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(12)
        .frame(width: 320)
    }
}

/// Content of the always-on-top floating panel: only sessions that need attention.
struct PanelContent: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var settings: AmpelSettings
    @State private var hovering = false

    /// Room on every side that is always part of the window but only shows
    /// (as the grab area) while the mouse is over the panel. Because the window
    /// never resizes on hover, nothing shifts and the grip stays in place.
    static let grabMargin: CGFloat = 8

    private var active: [SessionSnapshot] { SessionScanner.active(store.sessions) }

    /// Indent only below a parent that the panel shows too.
    private func indent(_ session: SessionSnapshot, in shown: [SessionSnapshot]) -> Int {
        guard let parent = session.parentHostSessionId,
              shown.contains(where: { $0.hostSessionId == parent }) else { return 0 }
        return session.depth
    }

    @Environment(\.colorScheme) private var colorScheme

    /// Outline that keeps text readable when the glass gets transparent:
    /// dark around light text (dark mode), light around dark text (light mode).
    private var haloColor: Color { colorScheme == .dark ? .black : .white }

    var body: some View {
        let margin = Self.grabMargin
        let grab = hovering && !settings.panelLocked
        VStack(alignment: .leading, spacing: 0) {
            if active.isEmpty {
                HStack(spacing: 8) {
                    LED(light: .idle, size: 10 * settings.panelFontSize / 12)
                    if settings.panelShowsNames {
                        Text("All quiet").foregroundStyle(Color(nsColor: .labelColor))
                    }
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 6)
            } else {
                let shown = active
                ForEach(shown) { session in
                    SessionRow(session: session, compact: true,
                               showsTitle: settings.panelShowsNames,
                               showsTimer: settings.panelShowsTimes,
                               showsFolder: settings.panelShowsFolder,
                               indent: indent(session, in: shown),
                               scale: settings.panelFontSize / 12) { store.open(session) }
                }
            }
        }
        .font(.system(size: settings.panelFontSize))
        // The less glass there is behind the text, the more it needs its own
        // outline to stay readable on light and dark windows alike.
        .shadow(color: haloColor.opacity(0.9 * (1 - settings.panelOpacity)), radius: 1)
        .shadow(color: haloColor.opacity(0.6 * (1 - settings.panelOpacity)), radius: 3)
        .opacity(settings.panelTextOpacity)
        .padding(6)
        .fixedSize()
        .padding(margin)
        .background {
            ZStack(alignment: .top) {
                // One glass background that grows into the margin on hover.
                // At low opacity it still shows a little on hover, so it can be grabbed
                // (fully transparent window areas let clicks fall through).
                RoundedRectangle(cornerRadius: grab ? 14 : 10)
                    .fill(.regularMaterial)
                    .opacity(hovering ? max(settings.panelOpacity, 0.5) : settings.panelOpacity)
                    .padding(grab ? 0 : margin)
                    .allowsHitTesting(false)
                if !settings.panelLocked {
                    // Everything that is not a session row drags the window.
                    WindowDragArea()
                        .padding(grab ? 0 : margin)
                        .help("Drag here to move")
                }
                if grab {
                    Capsule()
                        .fill(Color.secondary.opacity(0.7))
                        .frame(width: 28, height: 4)
                        .padding(.top, 2)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: grab)
        }
        // Grey "minimise" button in the corner, like the yellow one of a
        // window: turns the panel off (back on via the menu).
        .overlay(alignment: .topLeading) {
            if hovering {
                Button { settings.panelEnabled = false } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 7, weight: .heavy))
                        .foregroundStyle(Color.black.opacity(0.6))
                        .frame(width: 12, height: 12)
                        .background(Circle().fill(Color(white: 0.62)))
                }
                .buttonStyle(.plain)
                .padding(2)
                .help("Hide the floating panel (turn it back on in the menu)")
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .onHover { hovering = $0 }
    }
}

/// An AppKit view that moves its window when dragged.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ nsView: DragView, context: Context) {}
}

/// Icon, slider with a tick at the default (snaps there), and its value.
struct SettingSlider: View {
    let symbol: String
    let help: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let standard: Double
    var step: Double? = nil
    var format: (Double) -> String = { "\(Int(($0 * 100).rounded())) %" }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .help(help)
            SnappingSlider(value: $value, range: range, standard: standard, step: step, format: format)
            Text(format(value))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
        }
    }
}

/// Slider with a tick at the default value that it snaps to (±2 % of the range).
struct SnappingSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let standard: Double
    var step: Double? = nil
    let format: (Double) -> String

    var body: some View {
        let snapDistance = (range.upperBound - range.lowerBound) * 0.02
        let snapping = Binding<Double>(
            get: { value },
            set: { new in value = abs(new - standard) <= snapDistance ? standard : new })
        Group {
            if let step { Slider(value: snapping, in: range, step: step) }
            else { Slider(value: snapping, in: range) }
        }
            .controlSize(.small)
            .background(alignment: .bottomLeading) {
                GeometryReader { geo in
                    // The track is inset by roughly half the knob on each side.
                    let inset: CGFloat = 7
                    let fraction = (standard - range.lowerBound) / (range.upperBound - range.lowerBound)
                    Capsule()
                        .fill(Color.secondary.opacity(value == standard ? 0.9 : 0.5))
                        .frame(width: 2, height: 5)
                        .position(x: inset + (geo.size.width - 2 * inset) * fraction,
                                  y: geo.size.height + 2)
                }
                .allowsHitTesting(false)
            }
            .help("Default: \(format(standard))")
    }
}

/// SSH hosts to watch: the Claude app's connections plus hand-added ones.
struct HostSettings: View {
    @ObservedObject var settings: AmpelSettings
    @State private var expanded = false
    @State private var newHost = ""
    @State private var invalid = false

    var body: some View {
        DisclosureGroup("SSH hosts (\(settings.enabledHosts.count))",
                        isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(settings.allHosts, id: \.self) { host in
                    HStack {
                        Toggle(host, isOn: Binding(
                            get: { !settings.disabledHosts.contains(host) },
                            set: { settings.setHost(host, enabled: $0) }))
                            .toggleStyle(.checkbox)
                            .lineLimit(1)
                        Spacer()
                        if settings.manualHosts.contains(host) {
                            Button {
                                settings.removeHost(host)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("Remove host")
                        } else {
                            Text("from Claude app").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                HStack {
                    TextField("add user@host", text: $newHost)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(add)
                    Button("Add", action: add)
                        .disabled(newHost.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if invalid {
                    Text("Invalid host or already added").font(.caption).foregroundStyle(.red)
                }
            }
            .padding(.top, 4)
        }
    }

    private func add() {
        invalid = !settings.addHost(newHost)
        if !invalid { newHost = "" }
    }
}
