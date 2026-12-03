import AmpelCore
import AppKit
import ServiceManagement

/// When the floating panel shows (if it is enabled at all).
enum PanelMode: String, CaseIterable, Identifiable {
    case activity, always
    var id: String { rawValue }

    var label: String {
        switch self {
        case .activity: "Only when active"
        case .always: "Always"
        }
    }
}

/// User preferences, persisted in UserDefaults.
final class AmpelSettings: ObservableObject {
    /// Floating panel on/off. Its sub-options keep their values while it is off.
    @Published var panelEnabled: Bool {
        didSet { UserDefaults.standard.set(panelEnabled, forKey: "panelEnabled") }
    }

    @Published var panelMode: PanelMode {
        didSet { UserDefaults.standard.set(panelMode.rawValue, forKey: "panelMode") }
    }

    @Published var appearance: AppearanceMode {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: "appearance")
            NSApp?.appearance = appearance.nsAppearance
        }
    }

    /// Text size of the panel in points (9 … 20).
    @Published var panelFontSize: Double {
        didSet { UserDefaults.standard.set(panelFontSize, forKey: "panelFontSize") }
    }

    /// Opacity of the panel's glass background (0 … 1).
    @Published var panelOpacity: Double {
        didSet { UserDefaults.standard.set(panelOpacity, forKey: "panelOpacity") }
    }

    /// Opacity of the panel's text and LEDs (0.3 … 1).
    @Published var panelTextOpacity: Double {
        didSet { UserDefaults.standard.set(panelTextOpacity, forKey: "panelTextOpacity") }
    }

    @Published var panelShowsFolder: Bool {
        didSet { UserDefaults.standard.set(panelShowsFolder, forKey: "panelShowsFolder") }
    }

    @Published var panelShowsNames: Bool {
        didSet { UserDefaults.standard.set(panelShowsNames, forKey: "panelShowsNames") }
    }

    @Published var panelShowsTimes: Bool {
        didSet { UserDefaults.standard.set(panelShowsTimes, forKey: "panelShowsTimes") }
    }

    @Published var soundOnRed: Bool {
        didSet {
            UserDefaults.standard.set(soundOnRed, forKey: "soundOnRed")
            if soundOnRed && !oldValue { RedSound.play() }   // preview when switched on
        }
    }

    @Published private(set) var launchAtLogin: Bool = false

    /// Pinned panel: no dragging, no hover grab margin.
    @Published var panelLocked: Bool {
        didSet { UserDefaults.standard.set(panelLocked, forKey: "panelLocked") }
    }

    /// Which system sound plays when a session turns red.
    @Published var redSound: String {
        didSet {
            UserDefaults.standard.set(redSound, forKey: "redSound")
            RedSound.play(redSound)   // preview the choice
        }
    }

    /// SSH hosts the user added by hand.
    @Published var manualHosts: [String] {
        didSet { UserDefaults.standard.set(manualHosts, forKey: "manualHosts") }
    }

    /// Hosts (auto or manual) the user switched off.
    @Published var disabledHosts: Set<String> {
        didSet { UserDefaults.standard.set(Array(disabledHosts), forKey: "disabledHosts") }
    }

    /// SSH hosts configured in the Claude app (`ssh_configs.json`).
    @Published private(set) var autoHosts: [String] = []

    var allHosts: [String] {
        var seen = Set<String>()
        return (autoHosts + manualHosts).filter { seen.insert($0).inserted }
    }

    var enabledHosts: Set<String> { Set(allHosts).subtracting(disabledHosts) }

    init() {
        let defaults = UserDefaults.standard
        appearance = AppearanceMode(rawValue: defaults.string(forKey: "appearance") ?? "") ?? .system
        let storedMode = defaults.string(forKey: "panelMode")
        panelMode = PanelMode(rawValue: storedMode ?? "") ?? .activity
        // Older versions stored "off" as a mode.
        panelEnabled = defaults.object(forKey: "panelEnabled") as? Bool ?? (storedMode != "off")
        panelShowsNames = defaults.object(forKey: "panelShowsNames") as? Bool ?? true
        panelOpacity = min(1, max(0, defaults.object(forKey: "panelOpacity") as? Double ?? 0.92))
        panelFontSize = min(20, max(9, defaults.object(forKey: "panelFontSize") as? Double ?? 12))
        panelTextOpacity = min(1, max(0.3, defaults.object(forKey: "panelTextOpacity") as? Double ?? 1))
        panelShowsFolder = defaults.bool(forKey: "panelShowsFolder")
        panelShowsTimes = defaults.object(forKey: "panelShowsTimes") as? Bool ?? true
        soundOnRed = defaults.object(forKey: "soundOnRed") as? Bool ?? true
        redSound = defaults.string(forKey: "redSound") ?? RedSound.defaultName
        panelLocked = defaults.bool(forKey: "panelLocked")
        manualHosts = defaults.stringArray(forKey: "manualHosts") ?? []
        disabledHosts = Set(defaults.stringArray(forKey: "disabledHosts") ?? [])
        reloadAutoHosts()

        // Agreed default: start at login. Register once on first launch.
        if !defaults.bool(forKey: "loginItemConfigured") {
            defaults.set(true, forKey: "loginItemConfigured")
            setLaunchAtLogin(true)
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            NSLog("Ampel: could not change login item: \(error)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func addHost(_ raw: String) -> Bool {
        let host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard RemoteReport.isValidHost(host), !allHosts.contains(host) else { return false }
        manualHosts.append(host)
        return true
    }

    func removeHost(_ host: String) {
        manualHosts.removeAll { $0 == host }
        disabledHosts.remove(host)
    }

    func setHost(_ host: String, enabled: Bool) {
        if enabled { disabledHosts.remove(host) } else { disabledHosts.insert(host) }
    }

    /// Re-reads the Claude app's SSH connections.
    func reloadAutoHosts() {
        struct Configs: Decodable {
            struct Config: Decodable { var sshHost: String? }
            var configs: [Config]?
        }
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/ssh_configs.json")
        let hosts = (try? JSONDecoder().decode(Configs.self, from: Data(contentsOf: url)))?
            .configs?.compactMap(\.sshHost).filter(RemoteReport.isValidHost) ?? []
        if hosts != autoHosts { autoHosts = hosts }
    }
}
