import AmpelCore
import AppKit
import Combine

/// The "needs input" sound. The NSSound must stay referenced while it plays;
/// a temporary `NSSound(named:)?.play()` is deallocated and cut off at once.
enum RedSound {
    /// "System" is the alert sound chosen in System Settings → Sound; the rest
    /// are the macOS system sounds (/System/Library/Sounds), gentlest first.
    static let system = "System"
    static let choices = [system, "Tink", "Pop", "Purr", "Bottle", "Morse", "Ping", "Frog",
                          "Blow", "Glass", "Hero", "Funk", "Submarine", "Basso", "Sosumi"]
    static let defaultName = "Tink"

    private static var current: NSSound?

    static func play(_ name: String = UserDefaults.standard.string(forKey: "redSound") ?? defaultName) {
        current?.stop()
        if name == system {
            NSSound.beep()
            return
        }
        current = NSSound(named: NSSound.Name(name))
        current?.play()
    }
}

/// Scans local sessions once per second, merges the latest results from SSH
/// hosts, and publishes everything to the UI.
final class SessionStore: ObservableObject {
    @Published private(set) var sessions: [SessionSnapshot] = []
    @Published private(set) var aggregate: Light = .idle
    /// host -> error message, for hosts that could not be reached.
    @Published private(set) var hostErrors: [String: String] = [:]

    private let remote = RemoteMonitor()
    private var clock = StateClock()
    private var cancellables = Set<AnyCancellable>()

    private let scanner = SessionScanner.standard
    private let queue = DispatchQueue(label: "ampel.scan", qos: .utility)
    private var timer: Timer?
    private var scanCount = 0
    /// Bumped on every acknowledgement so scans queued before it are dropped.
    private var seenGeneration = 0
    private let settings: AmpelSettings

    /// sessionId -> ms timestamp of when the user last acknowledged it.
    private var seen: [String: Int64]
    /// Everything that finished before the very first launch counts as seen.
    private let baseline: Int64

    private static let seenKey = "seenAt"
    private static let baselineKey = "seenBaseline"

    init(settings: AmpelSettings) {
        self.settings = settings
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.baselineKey) == nil {
            defaults.set(Self.nowMs(), forKey: Self.baselineKey)
        }
        baseline = Int64(defaults.integer(forKey: Self.baselineKey))
        seen = (defaults.dictionary(forKey: Self.seenKey) ?? [:])
            .compactMapValues { ($0 as? NSNumber)?.int64Value }
    }

    func start() {
        remote.onChange = { [weak self] in self?.refresh() }
        // Only the host lists, not every slider tick.
        Publishers.CombineLatest3(settings.$manualHosts, settings.$disabledHosts, settings.$autoHosts)
            .sink { [weak self] _ in
                // @Published fires before the change; read the new value next turn.
                DispatchQueue.main.async { self.map { $0.remote.setHosts($0.settings.enabledHosts) } }
            }
            .store(in: &cancellables)
        remote.start()

        refresh()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common)   // keep ticking while the menu is open
        self.timer = timer
    }

    func refresh() {
        let seenSnapshot = seen
        let baseline = baseline
        let scanner = scanner
        scanCount += 1
        let prune = scanCount % 600 == 1   // roughly every 10 minutes
        if scanCount % 60 == 0 { settings.reloadAutoHosts() }
        let generation = seenGeneration
        let remoteStates = remote.states

        var errors: [String: String] = [:]
        for case let (host, .failed(message)) in remoteStates { errors[host] = message }
        if errors != hostErrors { hostErrors = errors }

        queue.async { [weak self] in
            let seenAt: (String) -> Int64 = { seenSnapshot[$0] ?? baseline }
            let local = scanner.scan(seenAt: seenAt)
            if prune { scanner.pruneHookState(keeping: Set(local.map(\.id))) }
            var result = local
            for case let (host, .ok(report)) in remoteStates {
                result += scanner.snapshots(files: report.files, hooks: report.hooks,
                                            host: host, seenAt: seenAt)
            }
            DispatchQueue.main.async {
                guard let self, generation == self.seenGeneration else { return }
                self.apply(result, forgetGone: prune)
            }
        }
    }

    func markSeen(_ ids: [String]) {
        let now = Self.nowMs()
        for id in ids { seen[id] = now }
        seenGeneration += 1
        persistSeen()
        refresh()
    }

    /// Click on a session: acknowledge it and take the user there.
    func open(_ session: SessionSnapshot) {
        markSeen(SessionScanner.seenTogether(session, in: sessions))
        Jumper.jump(to: session, among: sessions)
    }

    func markAllSeen() {
        let now = Self.nowMs()
        for session in sessions { seen[session.id] = now }
        seenGeneration += 1
        persistSeen()
        refresh()
    }

    private func apply(_ scanned: [SessionSnapshot], forgetGone: Bool) {
        let result = SessionScanner.sorted(clock.update(scanned, now: Self.nowMs()))
        // Sound only for a session we already knew turning red, not for sessions
        // that are red when the app starts or when a host first reports in.
        let previous = Dictionary(sessions.map { ($0.id, $0.light) }, uniquingKeysWith: { a, _ in a })
        let newlyRed = result.contains { session in
            guard session.light == .needsInput, let before = previous[session.id] else { return false }
            return before != .needsInput
        }
        if newlyRed && settings.soundOnRed {
            RedSound.play()
        }

        if result != sessions { sessions = result }
        let aggregate = result.map(\.light).max() ?? .idle
        if aggregate != self.aggregate { self.aggregate = aggregate }

        // Occasionally forget old acknowledgements of sessions that are gone.
        // (Old only: an SSH host that is briefly unreachable must not lose its state.)
        if forgetGone {
            let live = Set(result.map(\.id))
            let cutoff = Self.nowMs() - 7 * 24 * 3600 * 1000
            let kept = seen.filter { live.contains($0.key) || $0.value > cutoff }
            if kept.count != seen.count {
                seen = kept
                persistSeen()
            }
        }
    }

    private func persistSeen() {
        UserDefaults.standard.set(seen, forKey: Self.seenKey)
    }

    private static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }
}
