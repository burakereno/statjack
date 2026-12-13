import Foundation
import ServiceManagement
import Testing
@testable import StatJack

@MainActor
struct MonitoringTests {
    private func settings(_ keys: [String: Any], permission: AlertPermission = .allowed) throws -> AppSettings {
        let name = "statjack.tests.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: name))
        store.setPersistentDomain(keys, forName: name)
        defer { store.removePersistentDomain(forName: name) }
        return AppSettings(defaults: store, permission: permission)
    }

    private func sample(_ used: UInt64, disk: DiskUsage? = nil) -> SystemSample {
        SystemSample(cpu: nil, memory: .init(total: 100, used: used, app: used, wired: 0, compressed: 0, free: 100 - used),
                     disk: disk, diskSampled: true, network: nil, gpuUtilization: nil,
                     gpuSampled: false, thermal: nil, thermalSampled: false)
    }

    @Test
    func diskOnlyWaitsForItsNextReadAndRetriesEarlyAfterFailure() throws {
        let config = try settings(["showCPU": false, "showDiskFree": true])
        let monitor = SystemMonitor(settings: config)
        defer { monitor.stopMonitoring() }
        monitor.startMonitoring(interval: 5)
        monitor.apply(sample(0))
        #expect(try #require(monitor.nextInterval) > 14)
        monitor.apply(sample(0, disk: .init(total: 100, available: 10)))
        #expect(try #require(monitor.nextInterval) > 299)
        for _ in 0..<10 { monitor.thresholdChanged(.disk) }
        #expect(monitor.ramHistory.count == 2)
        #expect(try #require(monitor.nextInterval) > 299)
    }

    @Test
    func deniedAlertsAloneDoNotPoll() throws {
        let config = try settings(["iconOnly": true, "cpuAlertEnabled": true, "ramAlertEnabled": true,
                                   "diskAlertEnabled": true, "ramAlertThreshold": 0], permission: .blocked)
        let monitor = SystemMonitor(settings: config)
        defer { monitor.stopMonitoring() }
        #expect(config.ramAlertThreshold == 5)
        #expect(monitor.isPolling == false)
    }

    @Test
    func delayedNotificationCannotOverwriteNewerSample() async throws {
        let config = try settings(["ramAlertEnabled": true])
        let (events, sink) = AsyncStream<Void>.makeStream()
        var gate: CheckedContinuation<Void, Never>?
        let monitor = SystemMonitor(settings: config) { _, _ in
            await withCheckedContinuation { gate = $0; sink.yield(()) }
            sink.finish()
        }
        defer { monitor.stopMonitoring() }
        var iterator = events.makeAsyncIterator()
        monitor.apply(sample(90, disk: .init(total: 100, available: 80)))
        #expect(monitor.menuBarDisk == "20%")
        _ = await iterator.next()
        monitor.stopMonitoring()
        monitor.startMonitoring(interval: 10)
        monitor.apply(sample(30, disk: .init(total: 100, available: 70)))
        gate?.resume()
        _ = await iterator.next()
        #expect(monitor.menuBarDisk == "30%")
        #expect(monitor.menuBarRAM == "30%")
    }

    @Test
    func loginApprovalIsReflectedAndCanBeCancelled() {
        final class Login: LoginItemService {
            var status: SMAppService.Status = .notRegistered
            func register() { status = .requiresApproval }
            func unregister() { status = .notRegistered }
        }
        let service = Login()
        let config = AppSettings(loginService: service)
        config.launchAtLogin = true
        #expect(config.loginStatus == .requiresApproval)
        #expect(config.launchAtLogin)
        config.launchAtLogin = false
        #expect(service.status == .notRegistered)
        service.status = .enabled
        config.refreshLoginStatus()
        #expect(config.loginStatus == .enabled)
    }

    @Test
    func bothNetworkLinesUseTheSamePeak() {
        let small = MetricPoint(time: 0, value: 1)
        let large = MetricPoint(time: 1, value: 100)
        #expect(MetricPoint.networkPeak(upload: [small], download: [large]) == 100)
        #expect(MetricPoint.networkPeak(upload: [large], download: [small]) == 100)
    }
}
