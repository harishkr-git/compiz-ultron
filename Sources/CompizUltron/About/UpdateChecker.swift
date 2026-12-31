import Foundation

/// A release number such as 1.2.0, compared part by part so that 1.10 is
/// newer than 1.9 and 1.2 is the same as 1.2.0.
struct ReleaseVersion: Comparable, CustomStringConvertible {
    let parts: [Int]

    /// Reads "1.2.0" or a tag like "v1.2.0". Nil if it doesn't start with a number.
    init?(_ text: String) {
        var text = Substring(text.trimmingCharacters(in: .whitespaces))
        if let first = text.first, first == "v" || first == "V" { text = text.dropFirst() }
        let digits = text.prefix { $0.isASCII && ($0.isNumber || $0 == ".") }
        let parts = digits.split(separator: ".").map { Int($0) }
        guard !parts.isEmpty, !parts.contains(nil) else { return nil }
        self.parts = parts.compactMap { $0 }
    }

    var description: String { parts.map(String.init).joined(separator: ".") }

    private static func compare(_ a: ReleaseVersion, _ b: ReleaseVersion) -> Int {
        for i in 0..<max(a.parts.count, b.parts.count) {
            let x = i < a.parts.count ? a.parts[i] : 0, y = i < b.parts.count ? b.parts[i] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        return 0
    }

    static func == (a: ReleaseVersion, b: ReleaseVersion) -> Bool { compare(a, b) == 0 }
    static func < (a: ReleaseVersion, b: ReleaseVersion) -> Bool { compare(a, b) < 0 }
}

/// Asks GitHub for the number of the newest release. This is the app's only
/// use of the internet, and it happens only when the user asks for it:
/// nothing calls it at launch or on a timer. It never downloads or installs
/// anything; the user gets the new version from the release's web page.
struct UpdateChecker {
    enum Outcome: Equatable {
        case upToDate
        case available(ReleaseVersion)
        case noReleases
        case failed
    }

    static let projectPage = URL(string: "https://github.com/harishkr-git/compiz-ultron")!
    /// Built here, not taken from the answer, so an answer can't send the
    /// user to some other site.
    static let releasePage = projectPage.appendingPathComponent("releases/latest")

    static var currentVersion: ReleaseVersion? {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap(ReleaseVersion.init)
    }

    var latestRelease = URL(string: "https://api.github.com/repos/harishkr-git/compiz-ultron/releases/latest")!

    func check(against current: ReleaseVersion) async -> Outcome {
        // Ephemeral: no cookies, and nothing kept on disk.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: latestRelease)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        // Fixed values: the defaults would give away the macOS version and
        // the user's languages.
        request.setValue("CompizUltron", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")

        do {
            let (data, response) = try await session.data(for: request)
            return Self.outcome(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data, current: current)
        } catch {
            NSLog("Compiz Ultron: update check failed: \(error.localizedDescription)")
            return .failed
        }
    }

    static func outcome(status: Int, data: Data, current: ReleaseVersion) -> Outcome {
        struct Release: Decodable { let tag_name: String }
        if status == 404 { return .noReleases }
        guard status == 200, let release = try? JSONDecoder().decode(Release.self, from: data),
              let latest = ReleaseVersion(release.tag_name) else { return .failed }
        return latest > current ? .available(latest) : .upToDate
    }
}
