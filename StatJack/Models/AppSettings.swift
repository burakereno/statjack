import Foundation
import Observation
import ServiceManagement
import UserNotifications

extension Notification.Name {
    /// Posted whenever an app setting changes. AppDelegate
    /// listens for this so the status item updates immediately instead of
    /// waiting for the next monitoring tick.
    static let statJackSettingsChanged = Notification.Name("StatJackSettingsChanged")
}

enum DockBadgeMetric: String, CaseIterable, Identifiable, Sendable {
    case cpu
    case ram
    case temperature
    case gpu

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpu: "CPU"
        case .ram: "RAM"
        case .temperature: "Thermal"
        case .gpu: "GPU"
        }
    }
}

enum MenuBarRefreshInterval: Double, CaseIterable, Identifiable, Sendable {
    case five = 5
    case ten = 10
    case fifteen = 15

    var id: Double { rawValue }

    var title: String {
        "\(Int(rawValue))s"
    }
}

enum AlertMetric: String { case cpu, ram, disk }

protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

enum AlertPermission {
    case unknown, allowed, blocked
}

/// Persistent app settings with native toggle support
@Observable
@MainActor
final class AppSettings {
    static let shared = AppSettings()

    @ObservationIgnored
    private let defaults: UserDefaults

    /// If true, show only the gauge icon — all other toggles disabled
    var iconOnly: Bool {
        didSet {
            defaults.set(iconOnly, forKey: "iconOnly")
            notifyChanged()
        }
    }

    /// Show CPU percentage in menu bar
    var showCPU: Bool {
        didSet {
            defaults.set(showCPU, forKey: "showCPU")
            notifyChanged()
        }
    }

    /// Show RAM percentage in menu bar
    var showRAM: Bool {
        didSet {
            defaults.set(showRAM, forKey: "showRAM")
            notifyChanged()
        }
    }

    /// Show disk usage in menu bar
    var showDisk: Bool {
        didSet {
            defaults.set(showDisk, forKey: "showDisk")
            notifyChanged()
        }
    }

    /// Show available disk space in GB independently of the usage percentage.
    var showDiskFree: Bool {
        didSet {
            defaults.set(showDiskFree, forKey: "showDiskFree")
            notifyChanged()
        }
    }

    var needsDiskMonitoring: Bool {
        (!iconOnly && (showDisk || showDiskFree)) || (diskAlertEnabled && alertPermission != .blocked)
    }

    /// Show network speed in menu bar
    var showNetwork: Bool {
        didSet {
            defaults.set(showNetwork, forKey: "showNetwork")
            notifyChanged()
        }
    }

    /// Show GPU usage in menu bar
    var showGPU: Bool {
        didSet {
            defaults.set(showGPU, forKey: "showGPU")
            notifyChanged()
        }
    }

    /// Show system thermal state in menu bar. UserDefaults key remains stable.
    var showTemperature: Bool {
        didSet {
            defaults.set(showTemperature, forKey: "showTemperature")
            notifyChanged()
        }
    }

    /// Show StatJack in the Dock
    var showDockIcon: Bool {
        didSet {
            defaults.set(showDockIcon, forKey: "showDockIcon")
            notifyChanged()
        }
    }

    /// Show CPU percentage as the Dock icon badge
    var showDockBadge: Bool {
        didSet {
            defaults.set(showDockBadge, forKey: "showDockBadge")
            notifyChanged()
        }
    }

    /// Metric shown on the Dock icon badge
    var dockBadgeMetric: DockBadgeMetric {
        didSet {
            defaults.set(dockBadgeMetric.rawValue, forKey: "dockBadgeMetric")
            notifyChanged()
        }
    }

    /// Menu bar refresh interval while the popover is closed
    var menuBarRefreshInterval: MenuBarRefreshInterval {
        didSet {
            defaults.set(menuBarRefreshInterval.rawValue, forKey: "menuBarRefreshInterval")
            notifyChanged()
        }
    }

    @ObservationIgnored private let loginService: any LoginItemService
    private(set) var loginStatus: SMAppService.Status
    private(set) var loginError: String?

    var launchAtLogin: Bool {
        get { loginStatus == .enabled || loginStatus == .requiresApproval }
        set {
            let service = loginService
            loginError = nil
            do {
                if newValue && service.status == .notRegistered {
                    try service.register()
                } else if !newValue && [.enabled, .requiresApproval].contains(service.status) {
                    try service.unregister()
                }
            } catch {
                loginError = error.localizedDescription
            }
            refreshLoginStatus()
        }
    }

    func refreshLoginStatus() {
        loginStatus = loginService.status
    }

    func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private(set) var alertPermission: AlertPermission = .unknown
    @ObservationIgnored private var permissionRequestInFlight = false
    @ObservationIgnored private var pendingAuthorization = false

    var wantsAlerts: Bool { cpuAlertEnabled || ramAlertEnabled || diskAlertEnabled }

    func refreshAlertPermission(ask: Bool = false) {
        guard wantsAlerts else { return }
        guard !permissionRequestInFlight else {
            if ask { pendingAuthorization = true }
            return
        }
        permissionRequestInFlight = true
        Task {
            let center = UNUserNotificationCenter.current()
            if ask { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }
            let status = await center.notificationSettings().authorizationStatus
            permissionRequestInFlight = false
            if pendingAuthorization {
                pendingAuthorization = false
                if !ask && status == .notDetermined {
                    refreshAlertPermission(ask: true)
                    return
                }
            }
            let permission: AlertPermission = switch status {
            case .authorized, .provisional: .allowed
            case .denied: .blocked
            default: .unknown
            }
            if permission != alertPermission {
                alertPermission = permission
                notifyChanged()
            }
        }
    }

    /// Notify when CPU usage exceeds threshold
    var cpuAlertEnabled: Bool {
        didSet {
            defaults.set(cpuAlertEnabled, forKey: "cpuAlertEnabled")
            if cpuAlertEnabled { refreshAlertPermission(ask: true) }
            notifyChanged()
        }
    }

    /// CPU alert threshold (percentage 5-100)
    var cpuAlertThreshold: Double {
        didSet {
            guard oldValue != cpuAlertThreshold else { return }
            defaults.set(cpuAlertThreshold, forKey: "cpuAlertThreshold")
            notifyChanged(threshold: .cpu)
        }
    }

    /// Notify when memory usage exceeds threshold
    var ramAlertEnabled: Bool {
        didSet {
            defaults.set(ramAlertEnabled, forKey: "ramAlertEnabled")
            if ramAlertEnabled { refreshAlertPermission(ask: true) }
            notifyChanged()
        }
    }

    /// RAM alert threshold (percentage 5-100)
    var ramAlertThreshold: Double {
        didSet {
            guard oldValue != ramAlertThreshold else { return }
            defaults.set(ramAlertThreshold, forKey: "ramAlertThreshold")
            notifyChanged(threshold: .ram)
        }
    }

    /// Notify when disk usage reaches the selected percentage.
    var diskAlertEnabled: Bool {
        didSet {
            defaults.set(diskAlertEnabled, forKey: "diskAlertEnabled")
            if diskAlertEnabled { refreshAlertPermission(ask: true) }
            notifyChanged()
        }
    }

    var diskAlertThreshold: Double {
        didSet {
            guard oldValue != diskAlertThreshold else { return }
            defaults.set(diskAlertThreshold, forKey: "diskAlertThreshold")
            notifyChanged(threshold: .disk)
        }
    }

    private func notifyChanged(threshold: AlertMetric? = nil) {
        NotificationCenter.default.post(name: .statJackSettingsChanged, object: self,
                                        userInfo: threshold.map { ["threshold": $0] })
    }

    private static func threshold(_ value: Double?, fallback: Double) -> Double {
        guard let value, value.isFinite else { return fallback }
        return min(100, max(5, value))
    }

    init(defaults: UserDefaults = .standard, permission: AlertPermission = .unknown,
         loginService: any LoginItemService = SMAppService.mainApp) {
        self.loginService = loginService
        self.defaults = defaults
        self.alertPermission = permission

        // Default: icon only OFF, CPU ON, others OFF
        self.iconOnly = defaults.object(forKey: "iconOnly") as? Bool ?? false
        self.showCPU = defaults.object(forKey: "showCPU") as? Bool ?? true
        self.showRAM = defaults.object(forKey: "showRAM") as? Bool ?? false
        self.showDisk = defaults.object(forKey: "showDisk") as? Bool ?? false
        self.showDiskFree = defaults.object(forKey: "showDiskFree") as? Bool ?? false
        self.showNetwork = defaults.object(forKey: "showNetwork") as? Bool ?? false
        self.showGPU = defaults.object(forKey: "showGPU") as? Bool ?? false
        self.showTemperature = defaults.object(forKey: "showTemperature") as? Bool ?? false
        self.showDockIcon = defaults.object(forKey: "showDockIcon") as? Bool ?? false
        self.showDockBadge = defaults.object(forKey: "showDockBadge") as? Bool ?? false
        let dockBadgeMetricRaw = defaults.string(forKey: "dockBadgeMetric")
        self.dockBadgeMetric = dockBadgeMetricRaw.flatMap(DockBadgeMetric.init(rawValue:)) ?? .cpu
        let refreshIntervalRaw = defaults.object(forKey: "menuBarRefreshInterval") as? Double
        self.menuBarRefreshInterval = refreshIntervalRaw.flatMap(MenuBarRefreshInterval.init(rawValue:)) ?? .ten
        self.loginStatus = loginService.status
        self.cpuAlertEnabled = defaults.object(forKey: "cpuAlertEnabled") as? Bool ?? false
        self.cpuAlertThreshold = Self.threshold(defaults.object(forKey: "cpuAlertThreshold") as? Double, fallback: 90)
        self.ramAlertEnabled = defaults.object(forKey: "ramAlertEnabled") as? Bool ?? false
        self.ramAlertThreshold = Self.threshold(defaults.object(forKey: "ramAlertThreshold") as? Double, fallback: 85)
        self.diskAlertEnabled = defaults.object(forKey: "diskAlertEnabled") as? Bool ?? false
        self.diskAlertThreshold = Self.threshold(defaults.object(forKey: "diskAlertThreshold") as? Double, fallback: 90)
    }
}
