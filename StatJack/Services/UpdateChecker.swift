import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class UpdateChecker {
    static let shared = UpdateChecker()

    private static let owner = "burakereno"
    private static let repo = "statjack"
    nonisolated private static let assetName = "StatJack.dmg"
    private static let manifestName = "StatJack.dmg.update.json"
    private static let productionBundleIdentifier = "com.statjack.app"
    private static let appBundleName = "StatJack.app"
    private static let executableName = "StatJack"
    private static let checkInterval: TimeInterval = 2 * 60 * 60
    private static let automaticInterval: TimeInterval = 30 * 60

    private(set) var latestVersion: String?
    private(set) var downloadURL: URL?
    private var manifest: UpdateManifest?
    private var retryAfter: Date?
    private(set) var lastSuccessfulCheck: Date?
    private(set) var lastCheckSucceeded = false
    private(set) var installing = false
    typealias Request = @Sendable (URL, Bool) async throws -> (URL, Data)
    private let request: Request
    private let installedVersion: String?
    private let now: () -> Date
    private(set) var isChecking = false
    private(set) var isDownloading = false
    private(set) var downloadProgress: Double = 0
    private(set) var lastError: String?
    private(set) var lastCheckedAt: Date?
    private(set) var lastCheckCompletedAt: Date?

    var currentVersion: String {
        installedVersion ?? Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    var updateAvailable: Bool {
        guard checksEnabled else { return false }
        guard let latestVersion else { return false }
        return Self.compare(latestVersion, isNewerThan: currentVersion)
    }

    var isUpToDate: Bool {
        guard lastCheckSucceeded, let latestVersion, lastError == nil else { return false }
        return !Self.compare(latestVersion, isNewerThan: currentVersion)
    }

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var progressObservation: NSKeyValueObservation?

    private var isProductionBuild: Bool {
        Bundle.main.bundleIdentifier == Self.productionBundleIdentifier
            && Bundle.main.object(forInfoDictionaryKey: "StatJackDistribution") as? Bool == true
    }

    var checksEnabled: Bool { isProductionBuild || installedVersion != nil }

    init(installedVersion: String? = nil, now: @escaping () -> Date = Date.init,
         request: @escaping Request = { try await UpdateHTTP.request(url: $0, head: $1) }) {
        self.installedVersion = installedVersion
        self.request = request
        self.now = now
    }

    func start() {
        guard isProductionBuild else { return }
        timer?.invalidate()
        if let expected = UserDefaults.standard.string(forKey: "pendingUpdateVersion") {
            UserDefaults.standard.removeObject(forKey: "pendingUpdateVersion")
            if Self.compare(expected, isNewerThan: currentVersion) {
                lastError = "StatJack couldn’t finish installing \(expected). You’re still on \(currentVersion)."
                scheduleChecks()
                return
            }
        }
        scheduleChecks()
        Task { @MainActor in
            await UpdateChecker.shared.checkForUpdates(force: false, reportsErrors: false)
        }
    }

    private func scheduleChecks() {
        timer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { _ in
            Task { @MainActor in
                await UpdateChecker.shared.checkForUpdates(force: false, reportsErrors: false)
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        progressObservation?.invalidate()
        progressObservation = nil
    }

    func checkForUpdates(force: Bool = false) async {
        await checkForUpdates(force: force, reportsErrors: force)
    }

    private let flight = UpdateFlight()

    private func checkForUpdates(force: Bool, reportsErrors: Bool) async {
        if !reportsErrors && updateAvailable { return }
        await flight.run(manual: reportsErrors) { [self] in
            await performCheck(force: force, reportsErrors: reportsErrors)
        }
    }

    private func performCheck(force: Bool, reportsErrors: Bool) async {
        guard checksEnabled, !isChecking, !isDownloading, !installing else { return }
        let start = now()
        if let retryAfter, start < retryAfter {
            if reportsErrors { lastError = UpdateError.retryLater(0).localizedDescription }
            return
        }
        if let lastCheckedAt, start.timeIntervalSince(lastCheckedAt) < (force ? 5 : Self.automaticInterval),
           start >= lastCheckedAt {
            if reportsErrors && !lastCheckSucceeded { lastError = lastFailure }
            return
        }

        lastCheckedAt = start
        isChecking = true
        lastCheckSucceeded = false
        if reportsErrors { lastError = nil }
        defer {
            lastCheckCompletedAt = now()
            isChecking = false
        }
        do {
            let url = URL(string: "https://github.com/\(Self.owner)/\(Self.repo)/releases/latest")!
            let (resolved, _) = try await request(url, true)
            let info = try Self.releaseInfo(fromResolvedLatestURL: resolved)
            var validated: UpdateManifest?
            if Self.compare(info.version, isNewerThan: currentVersion) {
                _ = try await request(info.downloadURL, true)
                let (_, data) = try await request(info.manifestURL, false)
                guard data.count <= UpdateHTTP.manifestLimit,
                      let metadata = try? JSONDecoder().decode(UpdateManifest.self, from: data) else {
                    throw UpdateError.invalidManifest
                }
                try UpdateSecurity.validate(manifest: metadata, expectedVersion: info.version,
                                            expectedAsset: Self.assetName,
                                            expectedBundleIdentifier: Self.productionBundleIdentifier)
                validated = metadata
            }
            latestVersion = info.version
            downloadURL = validated == nil ? nil : info.downloadURL
            manifest = validated
            lastError = nil
            lastFailure = nil
            lastSuccessfulCheck = now()
            lastCheckSucceeded = true
        } catch {
            recordFailure(error, visible: flight.report)
        }
    }

    @ObservationIgnored private var lastFailure: String?

    private func recordFailure(_ error: Error, visible: Bool) {
        if case UpdateError.retryLater(let interval) = error {
            retryAfter = now().addingTimeInterval(interval)
        }
        lastFailure = error.localizedDescription
        if visible { lastError = lastFailure }
    }

    func downloadAndInstall() {
        guard isProductionBuild else {
            lastError = "Updates are disabled for local builds."
            return
        }

        guard Bundle.main.bundlePath.hasPrefix("/Applications/") else {
            lastError = UpdateError.notInstalled.localizedDescription
            return
        }
        guard !isDownloading, !isChecking, !installing else { return }
        if let retryAfter, now() < retryAfter {
            lastError = UpdateError.retryLater(0).localizedDescription
            return
        }

        guard updateAvailable, let downloadURL, let manifest, let latestVersion else {
            lastError = "Update download is unavailable."
            return
        }

        isDownloading = true
        downloadProgress = 0
        lastError = nil

        let task = UpdateHTTP.session.downloadTask(with: downloadURL) { [weak self] tmpURL, response, error in
            // URLSession owns tmpURL only until this callback returns.
            let retained = Result {
                if let response, !UpdateHTTP.accepts(response.url) { throw UpdateError.badResponse }
                return try Self.retainDownload(at: tmpURL, response: response, error: error)
            }
            Task { @MainActor in
                guard let self else {
                    if case .success(let file) = retained {
                        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                    }
                    return
                }
                defer {
                    self.progressObservation?.invalidate()
                    self.progressObservation = nil
                    self.isDownloading = false
                    self.downloadProgress = 0
                }

                let destination: URL
                do {
                    destination = try retained.get()
                } catch {
                    self.recordFailure(error, visible: true)
                    return
                }

                do {
                    let assetName = Self.assetName
                    let bundleIdentifier = Self.productionBundleIdentifier
                    try await Task.detached {
                        try UpdateSecurity.verify(
                            manifest: manifest,
                            artifactURL: destination,
                            expectedVersion: latestVersion,
                            expectedAsset: assetName,
                            expectedBundleIdentifier: bundleIdentifier
                        )
                    }.value
                    try self.installUpdate(
                        dmgURL: destination,
                        expectedVersion: latestVersion,
                        expectedSHA256: manifest.sha256.lowercased()
                    )
                } catch {
                    try? FileManager.default.removeItem(at: destination.deletingLastPathComponent())
                    self.recordFailure(error, visible: true)
                }
            }
        }

        progressObservation = task.progress.observe(\.fractionCompleted) { [weak self] progress, _ in
            Task { @MainActor in
                if self?.isDownloading == true { self?.downloadProgress = progress.fractionCompleted }
            }
        }
        task.resume()
    }

    nonisolated static func retainDownload(at url: URL?, response: URLResponse?, error: Error?) throws -> URL {
        if let error { throw error }
        guard let url, let http = response as? HTTPURLResponse else { throw UpdateError.badResponse }
        if http.statusCode == 429 || http.statusCode == 503 { try UpdateHTTP.check(http) }
        guard http.statusCode == 200 else { throw UpdateError.badResponse }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 else { throw UpdateError.badResponse }
        guard size <= UpdateHTTP.imageLimit else { throw UpdateError.tooLarge }
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("statjack-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let destination = directory.appendingPathComponent(assetName)
            try fm.moveItem(at: url, to: destination)
            return destination
        } catch {
            try? fm.removeItem(at: directory)
            throw error
        }
    }

    private func installUpdate(dmgURL: URL, expectedVersion: String, expectedSHA256: String) throws {
        let currentBundle = URL(fileURLWithPath: Bundle.main.bundlePath)
        guard currentBundle.path.hasPrefix("/Applications/") else { throw UpdateError.notInstalled }
        let installer = try UpdateSecurity.launchInstaller(
            parentPID: ProcessInfo.processInfo.processIdentifier, dmgURL: dmgURL, targetURL: currentBundle,
            expectedBundleIdentifier: Self.productionBundleIdentifier, expectedVersion: expectedVersion,
            appBundleName: Self.appBundleName, executableName: Self.executableName, expectedSHA256: expectedSHA256
        )

        installing = true
        Task { @MainActor in
            let work = dmgURL.deletingLastPathComponent()
            let deadline = ContinuousClock.now.advanced(by: .seconds(120))
            while installer.isRunning, ContinuousClock.now < deadline {
                if FileManager.default.fileExists(atPath: work.appendingPathComponent("ready").path) {
                    UserDefaults.standard.set(expectedVersion, forKey: "pendingUpdateVersion")
                    NSApp.terminate(nil)
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            installing = false
            if installer.isRunning {
                lastError = "Update preparation timed out. StatJack will keep running."
            } else {
                let error = try? String(contentsOf: work.appendingPathComponent("error"), encoding: .utf8)
                lastError = error?.trimmingCharacters(in: .whitespacesAndNewlines)
                    ?? "Couldn’t start the update. Check your Applications folder permissions and try again."
                try? FileManager.default.removeItem(at: work)
            }
        }
    }

    static func compare(_ a: String, isNewerThan b: String) -> Bool {
        let parsedA = parse(a)
        let parsedB = parse(b)

        for index in 0..<max(parsedA.count, parsedB.count) {
            let valueA = index < parsedA.count ? parsedA[index] : 0
            let valueB = index < parsedB.count ? parsedB[index] : 0
            if valueA != valueB { return valueA > valueB }
        }

        return false
    }

    static func releaseInfo(fromResolvedLatestURL url: URL) throws -> UpdateReleaseInfo {
        let path = url.pathComponents
        guard url.scheme == "https", url.host == "github.com", path.count == 6,
              Array(path.prefix(5)) == ["/", owner, repo, "releases", "tag"],
              let tag = path.last,
              url.absoluteString == "https://github.com/\(owner)/\(repo)/releases/tag/\(tag)",
              tag.range(of: #"^v(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$"#,
                        options: .regularExpression) != nil else {
            throw UpdateError.missingVersion
        }

        let version = String(tag.dropFirst())

        let downloadURL = URL(string: "https://github.com/\(owner)/\(repo)/releases/download/\(tag)/\(assetName)")!
        let manifestURL = URL(string: "https://github.com/\(owner)/\(repo)/releases/download/\(tag)/\(manifestName)")!
        return UpdateReleaseInfo(version: version, downloadURL: downloadURL, manifestURL: manifestURL)
    }

    private static func parse(_ value: String) -> [Int] {
        value
            .split(separator: ".")
            .map { Int($0) ?? 0 }
    }
}

enum UpdateError: LocalizedError, Equatable {
    case notInstalled
    case badResponse
    case badStatus(Int)
    case missingAsset(String)
    case missingVersion
    case invalidManifest
    case tooLarge
    case retryLater(TimeInterval)

    var errorDescription: String? {
        switch self {
        case .tooLarge:
            return "The update exceeds the download limit."
        case .retryLater:
            return "GitHub is busy. Try again later."
        case .notInstalled:
            return "Move StatJack to Applications before updating."
        case .badResponse:
            return "GitHub returned an invalid response"
        case .badStatus(let statusCode):
            return "GitHub returned HTTP \(statusCode)"
        case .missingAsset(let assetName):
            return "GitHub release is missing \(assetName)"
        case .missingVersion:
            return "GitHub release is missing a version tag"
        case .invalidManifest:
            return "GitHub release contains an invalid update manifest"
        }
    }
}

struct UpdateReleaseInfo: Equatable {
    let version: String
    let downloadURL: URL
    let manifestURL: URL
}

@MainActor
final class UpdateFlight {
    private var inFlight: Task<Void, Never>?
    private(set) var report = false
    func run(manual: Bool, operation: @escaping @MainActor () async -> Void) async {
        if let inFlight {
            report = report || manual
            await inFlight.value
            return
        }
        report = manual
        let task = Task { await operation() }
        inFlight = task
        await task.value
        inFlight = nil
    }
}
