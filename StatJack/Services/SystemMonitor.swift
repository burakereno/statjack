import Foundation
import Observation
import UserNotifications

/// Schedules only the metrics currently needed by the panel, menu, Dock or alerts.
@Observable
@MainActor
final class SystemMonitor {
    private struct MetricSelection: Equatable, Sendable {
        let cpu: Bool
        let memory: Bool
        let disk: Bool
        let network: Bool
        let gpu: Bool
        let thermal: Bool
        var any: Bool { cpu || memory || disk || network || gpu || thermal }
    }

    let cpuMonitor = CPUMonitor()
    let memoryMonitor = MemoryMonitor()
    let diskMonitor = DiskMonitor()
    let networkMonitor = NetworkMonitor()
    let gpuMonitor = GPUMonitor()
    let thermalMonitor = ThermalMonitor()

    /// Uptime in seconds since boot
    var uptime: TimeInterval = 0

    /// Individual menu bar display values
    var menuBarCPU: String = "--"
    var menuBarRAM: String = "0%"
    var menuBarDisk: String = "--"
    var menuBarDiskFree: String = "--"
    var menuBarNet: String = "--"
    var menuBarGPU: String = "--"
    var menuBarTemp: String = "OK"

    /// Rolling history of recent samples for sparkline rendering.
    /// Capped at `historyCapacity` entries; appended on every tick.
    var cpuHistory: [MetricPoint] = []
    var ramHistory: [MetricPoint] = []
    var netUploadHistory: [MetricPoint] = []
    var netDownloadHistory: [MetricPoint] = []
    var gpuHistory: [MetricPoint] = []
    var thermalHistory: [MetricPoint] = []

    @ObservationIgnored
    static let historyCapacity = 60

    @ObservationIgnored private let cpuAlert = UsageAlert()
    @ObservationIgnored private let ramAlert = UsageAlert()
    @ObservationIgnored private let diskAlert = UsageAlert()
    @ObservationIgnored private var selection: MetricSelection?

    @ObservationIgnored
    private var timer: Timer?
    @ObservationIgnored
    private var currentInterval: TimeInterval = 0
    @ObservationIgnored
    private var collectAllMetrics = false
    @ObservationIgnored
    private var pendingRefresh = false
    @ObservationIgnored private var nextThermal: ContinuousClock.Instant?
    @ObservationIgnored private var nextDisk: ContinuousClock.Instant?
    @ObservationIgnored private var diskFailures = 0
    @ObservationIgnored private let deliver: @MainActor (String, String) async throws -> Void
    @ObservationIgnored
    private var samplingTask: Task<Void, Never>?
    @ObservationIgnored
    private let bootDate: Date?

    @ObservationIgnored private let settings: AppSettings
    var isPolling: Bool { timer != nil }

    init(settings: AppSettings? = nil,
         deliver: (@MainActor (String, String) async throws -> Void)? = nil) {
        self.deliver = deliver ?? Self.postAlert
        self.settings = settings ?? .shared
        bootDate = Self.loadBootDate()
        startMonitoring(interval: self.settings.menuBarRefreshInterval.rawValue)
    }

    func startMonitoring(interval: TimeInterval, collectAllMetrics: Bool = false) {
        self.collectAllMetrics = collectAllMetrics
        let next = metricSelection()
        if !settings.cpuAlertEnabled || settings.alertPermission == .blocked { cpuAlert.reset() }
        if !settings.ramAlertEnabled || settings.alertPermission == .blocked { ramAlert.reset() }
        if !settings.diskAlertEnabled || settings.alertPermission == .blocked { diskAlert.reset() }
        if next.disk, let nextDisk, nextDisk > .now { evaluate(.disk) }
        guard next.any else { stopMonitoring(); return }
        guard selection != next || currentInterval != interval else { return }
        samplingTask?.cancel()
        samplingTask = nil
        pendingRefresh = false
        if !next.cpu { resetCPU() }
        if !next.network { resetNetwork() }
        if !next.disk {
            nextDisk = nil
            diskFailures = 0
        }
        if !next.thermal { nextThermal = nil }
        selection = next
        currentInterval = interval
        schedule()
    }

    private func resetCPU() {
        cpuMonitor.resetBaseline()
        cpuHistory.removeAll()
        menuBarCPU = "--"
    }

    private func resetNetwork() {
        networkMonitor.pause()
        netUploadHistory.removeAll()
        netDownloadHistory.removeAll()
        menuBarNet = "--"
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        selection = nil
        pendingRefresh = false
        samplingTask?.cancel()
        samplingTask = nil
        nextDisk = nil
        diskFailures = 0
        nextThermal = nil
        resetCPU()
        resetNetwork()
        cpuAlert.reset()
        ramAlert.reset()
        diskAlert.reset()
    }

    func refreshNow() {
        guard selection != nil else { return }
        tick()
    }

    var nextInterval: TimeInterval? {
        guard let selection else { return nil }
        let now = ContinuousClock.now
        // When a live metric is active, fold slower reads into its next tick.
        if selection.cpu || selection.memory || selection.network || selection.gpu { return currentInterval }
        var delay = TimeInterval.infinity
        for (enabled, deadline) in [(selection.disk, nextDisk), (selection.thermal, nextThermal)] where enabled {
            let distance = now.duration(to: deadline ?? now).components
            delay = min(delay, Double(distance.seconds) + Double(distance.attoseconds) / 1e18)
        }
        return max(0.05, delay)
    }

    private func schedule() {
        timer?.invalidate()
        guard let interval = nextInterval else { timer = nil; return }
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = min(interval * 0.1, 1)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard let selection else { return }
        guard samplingTask == nil else { pendingRefresh = true; return }
        timer?.invalidate()
        let now = ContinuousClock.now
        let sampleThermal = selection.thermal && (nextThermal ?? now) <= now
        let sampleDisk = selection.disk && (nextDisk ?? now) <= now
        guard selection.cpu || selection.memory || sampleDisk || selection.network || selection.gpu || sampleThermal else {
            schedule()
            return
        }
        samplingTask = Task { [weak self] in
            let sample = await Self.collectSample(selection: selection, sampleDisk: sampleDisk, sampleThermal: sampleThermal)
            guard !Task.isCancelled, let self else { return }
            self.apply(sample)
            self.samplingTask = nil
            self.schedule()
            NotificationCenter.default.post(name: .statJackValuesChanged, object: self)
            if self.pendingRefresh {
                self.pendingRefresh = false
                self.tick()
            }
        }
    }

    nonisolated private static func collectSample(
        selection: MetricSelection,
        sampleDisk: Bool,
        sampleThermal: Bool
    ) async -> SystemSample {
        SystemSample(
            cpu: selection.cpu ? CPUMonitor.sample() : nil,
            memory: selection.memory ? MemoryMonitor.sample() : nil,
            disk: sampleDisk ? DiskMonitor.sample() : nil,
            diskSampled: sampleDisk,
            network: selection.network ? NetworkMonitor.sample() : nil,
            gpuUtilization: selection.gpu ? GPUMonitor.sample() : nil,
            gpuSampled: selection.gpu,
            thermal: sampleThermal ? ThermalMonitor.sample() : nil,
            thermalSampled: sampleThermal
        )
    }

    private func metricSelection() -> MetricSelection {
        guard !collectAllMetrics else {
            return MetricSelection(cpu: true, memory: true, disk: true, network: true, gpu: true, thermal: true)
        }

        let dockMetric = settings.showDockIcon && settings.showDockBadge ? settings.dockBadgeMetric : nil
        let needsDockCPU = dockMetric == .cpu
        let needsDockMemory = dockMetric == .ram
        let needsDockGPU = dockMetric == .gpu
        let needsDockTemperature = dockMetric == .temperature
        let needsCPU = (!settings.iconOnly && settings.showCPU) || (settings.cpuAlertEnabled && settings.alertPermission != .blocked) || needsDockCPU
        let needsMemory = (!settings.iconOnly && settings.showRAM) || (settings.ramAlertEnabled && settings.alertPermission != .blocked) || needsDockMemory
        let needsDisk = settings.needsDiskMonitoring
        let needsNetwork = !settings.iconOnly && settings.showNetwork
        let needsGPU = (!settings.iconOnly && settings.showGPU) || needsDockGPU
        let needsTemperature = (!settings.iconOnly && settings.showTemperature) || needsDockTemperature
        return MetricSelection(
            cpu: needsCPU,
            memory: needsMemory,
            disk: needsDisk,
            network: needsNetwork,
            gpu: needsGPU,
            thermal: needsTemperature
        )
    }

    // A complete sample is committed synchronously. Notification delivery may
    // suspend, so it only receives copied values and never writes to a monitor.
    func apply(_ sample: SystemSample) {
        if let cpu = sample.cpu {
            if cpuMonitor.apply(cpu) {
                menuBarCPU = "\(Int(cpuMonitor.totalUsage))%"
                appendHistory(&cpuHistory, value: cpuMonitor.totalUsage)
                evaluate(.cpu)
            } else if !cpuMonitor.hasReading {
                menuBarCPU = "--"
            }
        }
        if let memory = sample.memory {
            memoryMonitor.apply(memory)
            menuBarRAM = "\(Int(memory.usedPercentage))%"
            appendHistory(&ramHistory, value: memory.usedPercentage)
            evaluate(.ram)
        }
        if sample.diskSampled {
            if let disk = sample.disk {
                diskFailures = 0
                nextDisk = .now.advanced(by: .seconds(300))
                diskMonitor.apply(disk)
                menuBarDisk = "\(Int(disk.usedPercentage))%"
                menuBarDiskFree = Formatters.menuBarDiskFreeSpace(disk.available)
                evaluate(.disk)
            } else {
                let delay = [15, 60, 300][diskFailures]
                diskFailures = min(2, diskFailures + 1)
                nextDisk = .now.advanced(by: .seconds(delay))
                diskMonitor.apply(DiskUsage(total: 0, available: 0))
                menuBarDisk = "--"
                menuBarDiskFree = "--"
            }
        }
        if let network = sample.network {
            networkMonitor.apply(network)
            if networkMonitor.hasSpeed {
                let usage = networkMonitor.networkUsage
                menuBarNet = "↑\(Formatters.formatSpeedCompact(usage.uploadSpeed)) ↓\(Formatters.formatSpeedCompact(usage.downloadSpeed))"
                appendHistory(&netUploadHistory, value: usage.uploadSpeed)
                appendHistory(&netDownloadHistory, value: usage.downloadSpeed)
            }
        }

        if sample.gpuSampled {
            gpuMonitor.apply(sample.gpuUtilization)
            if let g = gpuMonitor.utilization {
                appendHistory(&gpuHistory, value: g)
                menuBarGPU = "\(Int(g))%"
            } else {
                menuBarGPU = "--"
            }
        }

        if sample.thermalSampled {
            if let condition = sample.thermal {
                nextThermal = .now.advanced(by: .seconds(15))
                thermalMonitor.apply(condition)
                appendHistory(&thermalHistory, value: condition.level, maxGap: 40)
                menuBarTemp = condition.compactLabel
            }
        }

        updateUptime()
    }

    func thresholdChanged(_ metric: AlertMetric) {
        switch metric {
        case .cpu: cpuAlert.reset()
        case .ram: ramAlert.reset()
        case .disk: diskAlert.reset()
        }
        evaluate(metric)
    }

    private func evaluate(_ metric: AlertMetric) {
        guard settings.alertPermission == .allowed else { return }
        let alert: UsageAlert
        let value, threshold: Double
        let name: String
        var suffix = ""
        switch metric {
        case .cpu:
            guard settings.cpuAlertEnabled, cpuMonitor.hasReading else { return }
            (alert, name, value, threshold) = (cpuAlert, "CPU", cpuMonitor.totalUsage, settings.cpuAlertThreshold)
        case .ram:
            guard settings.ramAlertEnabled, memoryMonitor.memoryUsage.total > 0 else { return }
            (alert, name, value, threshold) = (ramAlert, "Memory", memoryMonitor.memoryUsage.usedPercentage, settings.ramAlertThreshold)
        case .disk:
            let disk = diskMonitor.diskUsage
            guard settings.diskAlertEnabled, disk.total > 0 else { return }
            (alert, name, value, threshold) = (diskAlert, "Disk", disk.usedPercentage, settings.diskAlertThreshold)
            suffix = " \(Formatters.formatDiskFreeSpace(disk.available)) free."
        }
        let body = "\(name) at \(Int(value))% (threshold \(Int(threshold))%).\(suffix)"
        alert.submit(value: value, threshold: threshold) { [deliver, settings] in
            do {
                try await deliver("High \(name) Usage", body)
            } catch {
                settings.refreshAlertPermission()
                throw error
            }
        }
    }

    private func appendHistory(_ history: inout [MetricPoint], value: Double, maxGap: TimeInterval? = nil) {
        let now = ProcessInfo.processInfo.systemUptime
        if let last = history.last, now - last.time > (maxGap ?? currentInterval * 2.5) {
            history.removeAll(keepingCapacity: true)
        }
        history.append(MetricPoint(time: now, value: value))
        if history.count > Self.historyCapacity {
            history.removeFirst(history.count - Self.historyCapacity)
        }
    }

    private static func postAlert(title: String, body: String) async throws {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        try await UNUserNotificationCenter.current().add(request)
    }

    private func updateUptime() {
        guard let bootDate else { return }
        uptime = Date().timeIntervalSince(bootDate)
    }

    private static func loadBootDate() -> Date? {
        var boottime = timeval()
        var size = MemoryLayout<timeval>.size
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        if sysctl(&mib, 2, &boottime, &size, nil, 0) == 0 {
            return Date(timeIntervalSince1970: TimeInterval(boottime.tv_sec))
        }
        return nil
    }
}

extension Notification.Name {
    /// Posted on the main thread whenever a monitoring tick has updated the
    /// menu-bar-visible values. AppDelegate listens for this so it can
    /// re-render the status item exactly once per change.
    static let statJackValuesChanged = Notification.Name("StatJackValuesChanged")
}
