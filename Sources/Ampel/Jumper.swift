import AmpelCore
import AppKit

/// Takes the user to a session: the chat in the Claude app, or the terminal
/// window/tab a `claude` process runs in.
enum Jumper {
    static func jump(to session: SessionSnapshot, among sessions: [SessionSnapshot]) {
        let context = session.host == nil
            ? TerminalContext(environment: ProcessTree.environment(of: session.pid))
            : TerminalContext(launchedBy: [], inClaudeApp: false)
        switch JumpTarget.for(session, among: sessions, context: context) {
        case .claudeApp(let url):
            NSWorkspace.shared.open(url)
        case .localProcess(let pid):
            focusTerminal(hosting: pid)
        case .none:
            break
        }
    }

    private static func focusTerminal(hosting pid: Int32) {
        // The first ancestor that is a regular GUI app hosts the terminal.
        guard let app = ProcessTree.ancestors(of: pid).lazy
            .compactMap({ NSRunningApplication(processIdentifier: $0) })
            .first(where: { $0.activationPolicy == .regular })
        else { return }

        guard let tty = ProcessTree.ttyPath(of: pid), isSafeTTY(tty),
              let script = tabScript(bundleId: app.bundleIdentifier, tty: tty)
        else {
            reopen(app)
            return
        }
        // Off the main thread: the first run may wait on the Automation consent dialog.
        scriptQueue.async {
            var error: NSDictionary?
            let result = NSAppleScript(source: script)?.executeAndReturnError(&error)
            let found = error == nil && result?.stringValue == "found"
            if let error { NSLog("Ampel: could not select terminal tab: \(error)") }
            if !found { DispatchQueue.main.async { reopen(app) } }
        }
    }

    /// NSAppleScript is not thread-safe; keep all use on one serial queue.
    private static let scriptQueue = DispatchQueue(label: "ampel.applescript")

    /// Like clicking the app's Dock icon: activates it and restores a
    /// minimised window, which `activate()` alone does not.
    private static func reopen(_ app: NSRunningApplication) {
        guard let url = app.bundleURL else {
            app.activate()
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    /// "/dev/ttys003": only letters and digits after the prefix, so it is safe
    /// to embed in AppleScript source.
    private static func isSafeTTY(_ tty: String) -> Bool {
        let name = tty.dropFirst("/dev/".count)
        return tty.hasPrefix("/dev/tty") && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// Selects the tab whose tty matches, for terminals that expose ttys to AppleScript.
    private static func tabScript(bundleId: String?, tty: String) -> String? {
        switch bundleId {
        case "com.apple.Terminal":
            return """
                tell application "Terminal"
                    set found to "missing"
                    repeat with w in windows
                        repeat with t in tabs of w
                            if tty of t is "\(tty)" then
                                set miniaturized of w to false
                                set selected of t to true
                                set index of w to 1
                                set found to "found"
                            end if
                        end repeat
                    end repeat
                    activate
                    return found
                end tell
                """
        case "com.googlecode.iterm2":
            return """
                tell application "iTerm2"
                    set found to "missing"
                    repeat with w in windows
                        repeat with t in tabs of w
                            repeat with s in sessions of t
                                if tty of s is "\(tty)" then
                                    try
                                        set miniaturized of w to false
                                    end try
                                    select w
                                    tell t to select
                                    tell s to select
                                    set found to "found"
                                end if
                            end repeat
                        end repeat
                    end repeat
                    activate
                    return found
                end tell
                """
        default:
            return nil
        }
    }
}
