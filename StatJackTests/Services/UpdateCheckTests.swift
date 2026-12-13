import Foundation
import Testing
@testable import StatJack

private actor ReleaseServer {
    var responses: [Result<(URL, Data), UpdateError>]
    private(set) var calls: [String] = []

    init(_ responses: [Result<(URL, Data), UpdateError>]) {
        self.responses = responses
    }

    func request(url: URL, head: Bool) throws -> (URL, Data) {
        calls.append((head ? "HEAD " : "GET ") + url.lastPathComponent)
        guard !responses.isEmpty else { throw UpdateError.badResponse }
        return try responses.removeFirst().get()
    }
}

@MainActor
struct UpdateCheckTests {
    private let tag = URL(string: "https://github.com/burakereno/statjack/releases/tag/v1.0.46")!

    @Test
    func unchangedVersionNeedsOneRequestAndFailureClearsConfirmation() async {
        let server = ReleaseServer([.success((tag, Data())), .failure(.badStatus(502)), .failure(.badStatus(502))])
        var time = Date()
        let checker = UpdateChecker(installedVersion: "1.0.46", now: { time }) { try await server.request(url: $0, head: $1) }
        await checker.checkForUpdates()
        await checker.checkForUpdates(force: true)
        #expect(await server.calls == ["HEAD latest"])
        #expect(checker.isUpToDate)
        let success = checker.lastSuccessfulCheck
        time.addTimeInterval(1801)
        await checker.checkForUpdates()
        #expect(checker.lastError == nil)
        #expect(checker.isUpToDate == false)
        #expect(checker.lastSuccessfulCheck == success)
        time.addTimeInterval(6)
        await checker.checkForUpdates(force: true)
        #expect(checker.lastError?.contains("502") == true)
        #expect(await server.calls.count == 3)
    }

    @Test
    func manualRetryHonorsServerDelay() async {
        let server = ReleaseServer([.failure(.retryLater(60)), .success((tag, Data()))])
        var time = Date()
        let checker = UpdateChecker(installedVersion: "1.0.46", now: { time }) { try await server.request(url: $0, head: $1) }
        await checker.checkForUpdates()
        time.addTimeInterval(59)
        await checker.checkForUpdates(force: true)
        #expect(await server.calls.count == 1)
        time.addTimeInterval(1)
        await checker.checkForUpdates(force: true)
        #expect(checker.isUpToDate)
        #expect(await server.calls.count == 2)
    }

    @Test(arguments: [true, false])
    func offerRequiresMatchingMetadata(valid: Bool) async throws {
        let metadata = UpdateManifest(version: valid ? "1.0.46" : "1.0.45", asset: "StatJack.dmg",
                                      sha256: String(repeating: "a", count: 64), bundleIdentifier: "com.statjack.app",
                                      teamIdentifier: UpdateSecurity.burakTeamIdentifier)
        let server = ReleaseServer([.success((tag, Data())), .success((tag, Data())),
                                    .success((tag, try JSONEncoder().encode(metadata)))])
        let checker = UpdateChecker(installedVersion: "1.0.45", request: { try await server.request(url: $0, head: $1) })
        await checker.checkForUpdates(force: true)
        #expect(await server.calls == ["HEAD latest", "HEAD StatJack.dmg", "GET StatJack.dmg.update.json"])
        #expect(checker.updateAvailable == valid)
        #expect((checker.lastError == nil) == valid)
    }

    @Test
    func rejectsUnrelatedHostsAndNonStableTags() throws {
        #expect(UpdateHTTP.accepts(URL(string: "https://example.test")) == false)
        #expect(UpdateHTTP.accepts(URL(string: "https://release-assets.githubusercontent.com/path")))
        for value in ["v01.2.3", "v1.02.0", "v1.2.0-beta", "v1.2.0?extra", "1.2.0"] {
            let url = try #require(URL(string: "https://github.com/burakereno/statjack/releases/tag/" + value))
            #expect(throws: UpdateError.missingVersion) {
                try UpdateChecker.releaseInfo(fromResolvedLatestURL: url)
            }
        }
    }

    @Test
    func failedPreparationPreservesInstalledAppAndUnrelatedBackup() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let work = root.appendingPathComponent("download")
        let target = root.appendingPathComponent("StatJack.app")
        let stale = root.appendingPathComponent(".StatJack.previous.$.app")
        for item in [target, stale, work] {
            try fm.createDirectory(at: item, withIntermediateDirectories: true)
        }
        let file = work.appendingPathComponent("StatJack.dmg")
        try Data("incomplete".utf8).write(to: file)
        let marker = target.appendingPathComponent("version")
        try Data("old".utf8).write(to: marker)
        let process = try UpdateSecurity.launchInstaller(
            parentPID: ProcessInfo.processInfo.processIdentifier, dmgURL: file, targetURL: target,
            expectedBundleIdentifier: "com.statjack.app", expectedVersion: "1.0.46",
            appBundleName: "StatJack.app", executableName: "StatJack",
            expectedSHA256: String(repeating: "0", count: 64)
        )
        process.waitUntilExit()
        #expect(process.terminationStatus != 0)
        #expect(try String(contentsOf: marker, encoding: .utf8) == "old")
        #expect(fm.fileExists(atPath: stale.path))
        #expect(try String(contentsOf: work.appendingPathComponent("error"), encoding: .utf8)
            .contains("SHA-256 mismatch"))
        let entries = try fm.contentsOfDirectory(atPath: root.path)
        #expect(entries.contains(where: { $0.hasPrefix(".StatJack.update.") }) == false)
    }

    @Test
    func rejectsCorruptImage() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("corrupt".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let manifest = UpdateManifest(version: "1.2.3", asset: "StatJack.dmg", sha256: String(repeating: "a", count: 64),
                                      bundleIdentifier: "com.statjack.app", teamIdentifier: UpdateSecurity.burakTeamIdentifier)
        #expect(throws: UpdateSecurityError.checksumMismatch) {
            try UpdateSecurity.verify(manifest: manifest, artifactURL: url, expectedVersion: "1.2.3",
                                      expectedAsset: "StatJack.dmg", expectedBundleIdentifier: "com.statjack.app")
        }
    }
}
