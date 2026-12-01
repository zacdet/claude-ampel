import AmpelCore
import Foundation

/// Polls Claude Code session state on SSH hosts.
///
/// Each host gets its own serial loop on a background queue, so a slow or
/// unreachable host never delays the local 1-second scan or the other hosts.
/// SSH runs non-interactively (BatchMode) over a shared ControlMaster
/// connection, so authentication happens at most once per `ControlPersist`.
final class RemoteMonitor {
    enum HostState: Equatable {
        case pending
        case ok(RemoteReport)
        case failed(String)
    }

    /// Latest result per host. Only touched on the main thread.
    private(set) var states: [String: HostState] = [:]
    var onChange: (() -> Void)?

    private var hosts: Set<String> = []
    private var running: Set<String> = []
    private var timer: Timer?
    private let interval: TimeInterval = 5
    private let timeout: TimeInterval = 15

    func start() {
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.pollAll() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func setHosts(_ newHosts: Set<String>) {
        let valid = newHosts.filter(RemoteReport.isValidHost)
        guard valid != hosts else { return }
        hosts = valid
        for host in states.keys where !valid.contains(host) { states[host] = nil }
        for host in valid where states[host] == nil { states[host] = .pending }
        onChange?()
        pollAll()
    }

    private func pollAll() {
        for host in hosts where !running.contains(host) {
            running.insert(host)
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let self else { return }
                let result = self.fetch(host)
                DispatchQueue.main.async {
                    self.running.remove(host)
                    guard self.hosts.contains(host) else { return }
                    if self.states[host] != result {
                        self.states[host] = result
                        self.onChange?()
                    }
                }
            }
        }
    }

    private func fetch(_ host: String) -> HostState {
        let controlDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/ampel")
        try? FileManager.default.createDirectory(at: controlDir, withIntermediateDirectories: true)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=8",
            "-o", "ServerAliveInterval=5",
            "-o", "ServerAliveCountMax=2",
            "-o", "ControlMaster=auto",
            "-o", "ControlPath=\(controlDir.path)/ssh-%C",
            "-o", "ControlPersist=600",
            "--", host, RemoteReport.command,
        ]
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return .failed("could not start ssh")
        }

        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)

        // Drain both pipes concurrently so neither can fill up and stall ssh.
        var errors = Data()
        let stderrDone = DispatchGroup()
        stderrDone.enter()
        DispatchQueue.global(qos: .utility).async {
            errors = stderr.fileHandleForReading.readDataToEndOfFile()
            stderrDone.leave()
        }
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        stderrDone.wait()
        process.waitUntilExit()
        killer.cancel()

        guard process.terminationStatus == 0 else {
            if process.terminationReason == .uncaughtSignal { return .failed("timed out") }
            let message = String(decoding: errors, as: UTF8.self)
                .split(whereSeparator: \.isNewline).last.map(String.init) ?? "error \(process.terminationStatus)"
            return .failed(message)
        }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        return .ok(RemoteReport.parse(String(decoding: output, as: UTF8.self), localNowMs: nowMs))
    }
}
