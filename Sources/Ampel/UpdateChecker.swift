import AmpelCore
import Foundation

/// Asks GitHub once a day for the latest release and remembers it if it is
/// newer than this build. Sends nothing about the user or their sessions.
final class UpdateChecker: ObservableObject {
    struct Update: Equatable {
        let version: String
        let url: URL
    }

    static let repo = "zacdet/claude-ampel"

    @Published private(set) var available: Update?
    private var timer: Timer?

    private var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    func start() {
        check()
        let timer = Timer(timeInterval: 24 * 3600, repeats: true) { [weak self] _ in self?.check() }
        timer.tolerance = 3600
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func check() {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Claude-Ampel", forHTTPHeaderField: "User-Agent")
        let current = currentVersion
        URLSession.shared.dataTask(with: request) { [weak self] data, _, _ in
            struct Release: Decodable { let tag_name: String }
            guard let data, let tag = try? JSONDecoder().decode(Release.self, from: data).tag_name,
                  AppVersion.isNewer(tag, than: current),
                  // Built from the tag, not taken from the response.
                  let url = URL(string: "https://github.com/\(Self.repo)/releases/tag/\(tag)")
            else { return }
            DispatchQueue.main.async { self?.available = Update(version: tag, url: url) }
        }.resume()
    }
}
