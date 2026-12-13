import SwiftUI

/// Settings view with native Toggle switches
struct SettingsView: View {
    @Bindable var settings = AppSettings.shared
    @Bindable private var updater = UpdateChecker.shared

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    var body: some View {
        VStack(spacing: 12) {
            // App Behavior
            MetricCardView(title: "Startup", systemImage: "power", showIcon: false) {
                toggleRow(
                    title: "Launch at Login",
                    subtitle: "Start StatJack automatically when you log in",
                    icon: "power",
                    isOn: $settings.launchAtLogin,
                    disabled: settings.loginStatus == .notFound
                )
                if settings.loginStatus == .requiresApproval {
                    Button("Allow StatJack in Login Items", action: settings.openLoginItems)
                        .font(.caption)
                } else if settings.loginStatus == .notFound {
                    Text("Move StatJack to Applications to start it at login.")
                        .font(.caption)
                }
                if let error = settings.loginError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }

            MetricCardView(title: "Dock", systemImage: AppIcons.dock, showIcon: false) {
                VStack(spacing: 0) {
                    toggleRow(
                        title: "Dock Icon",
                        subtitle: "Show StatJack in the Dock",
                        icon: AppIcons.dock,
                        isOn: $settings.showDockIcon
                    )

                    Divider().opacity(0.2).padding(.vertical, 2)

                    toggleRow(
                        title: "Badge",
                        subtitle: "Show a metric on the Dock icon",
                        icon: AppIcons.cpu,
                        isOn: $settings.showDockBadge,
                        disabled: !settings.showDockIcon
                    )

                    Divider().opacity(0.2).padding(.vertical, 2)

                    dockBadgeMetricRow(disabled: !settings.showDockIcon || !settings.showDockBadge)
                }
            }

            // Menu Bar Display
            MetricCardView(title: "Menu Bar Display", systemImage: AppIcons.menuBar, showIcon: false) {
                VStack(spacing: 0) {
                    toggleRow(
                        title: "Icon Only",
                        subtitle: "Show only the app icon",
                        icon: AppIcons.iconOnly,
                        isOn: $settings.iconOnly
                    )

                    Divider().opacity(0.2).padding(.vertical, 2)

                    toggleRow(
                        title: "CPU Usage",
                        subtitle: "e.g. 23%",
                        icon: AppIcons.cpu,
                        isOn: $settings.showCPU,
                        disabled: settings.iconOnly
                    )

                    Divider().opacity(0.2).padding(.vertical, 2)

                    toggleRow(
                        title: "RAM Usage",
                        subtitle: "e.g. 67%",
                        icon: AppIcons.ram,
                        isOn: $settings.showRAM,
                        disabled: settings.iconOnly
                    )

                    Divider().opacity(0.2).padding(.vertical, 2)

                    toggleRow(
                        title: "Disk Usage",
                        subtitle: "e.g. 71%",
                        icon: AppIcons.disk,
                        isOn: $settings.showDisk,
                        disabled: settings.iconOnly
                    )

                    Divider().opacity(0.2).padding(.vertical, 2)

                    toggleRow(
                        title: "Disk Free Space",
                        subtitle: "e.g. 74GB, excluding purgeable space",
                        icon: AppIcons.disk,
                        isOn: $settings.showDiskFree,
                        disabled: settings.iconOnly
                    )

                    Divider().opacity(0.2).padding(.vertical, 2)

                    toggleRow(
                        title: "Network Speed",
                        subtitle: "e.g. ↑500K ↓2M",
                        icon: AppIcons.network,
                        isOn: $settings.showNetwork,
                        disabled: settings.iconOnly
                    )

                    Divider().opacity(0.2).padding(.vertical, 2)

                    toggleRow(
                        title: "GPU Usage",
                        subtitle: "e.g. 35%",
                        icon: AppIcons.gpu,
                        isOn: $settings.showGPU,
                        disabled: settings.iconOnly
                    )

                    Divider().opacity(0.2).padding(.vertical, 2)

                    toggleRow(
                        title: "Thermal State",
                        subtitle: "e.g. OK or HIGH",
                        icon: AppIcons.temperature,
                        isOn: $settings.showTemperature,
                        disabled: settings.iconOnly
                    )
                }
            }

            // Alerts
            MetricCardView(title: "Alerts", systemImage: "bell", showIcon: false) {
                VStack(spacing: 0) {
                    if settings.wantsAlerts && settings.alertPermission != .allowed {
                        Text(settings.alertPermission == .blocked
                             ? "Alerts are paused. Allow StatJack notifications in System Settings."
                             : "Alerts will start once notifications are allowed.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.bottom, 6)
                    }
                    alertRow(
                        title: "CPU Alert",
                        subtitle: "Alert at or above this CPU usage",
                        icon: AppIcons.cpu,
                        isOn: $settings.cpuAlertEnabled,
                        threshold: $settings.cpuAlertThreshold
                    )

                    Divider().opacity(0.2).padding(.vertical, 2)

                    alertRow(
                        title: "RAM Alert",
                        subtitle: "Alert at or above this RAM usage",
                        icon: AppIcons.ram,
                        isOn: $settings.ramAlertEnabled,
                        threshold: $settings.ramAlertThreshold
                    )

                    Divider().opacity(0.2).padding(.vertical, 2)

                    alertRow(
                        title: "Disk Alert",
                        subtitle: "Used space includes purgeable files",
                        icon: AppIcons.disk,
                        isOn: $settings.diskAlertEnabled,
                        threshold: $settings.diskAlertThreshold
                    )
                }
            }

            // Refresh
            MetricCardView(title: "Refresh", systemImage: "timer", showIcon: false) {
                refreshIntervalRow()
            }

            // About
            MetricCardView(
                title: "About",
                systemImage: AppIcons.about,
                showIcon: false,
                headerAccessory: {
                    if updater.checksEnabled { updateCheckButton }
                }
            ) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("StatJack")
                                .font(.system(size: 13, weight: .bold))
                            Text("Version \(appVersion)")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        Text("Lightweight system monitor for macOS")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        updateStatusText
                    }
                    Spacer()
                    if updater.updateAvailable, let latest = updater.latestVersion {
                        UpdateButton(version: latest)
                    }
                }
            }
        }
        .onAppear { settings.refreshLoginStatus() }
    }

    private var updateCheckButton: some View {
        Button {
            Task { await updater.checkForUpdates(force: true) }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: updater.isChecking ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.clockwise")
                    .font(.system(size: 9, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                Text(updateCheckButtonTitle)
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(updateCheckButtonForeground)
            .frame(width: 86, height: 24)
            .background {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.primary.opacity(updater.isChecking ? 0.035 : 0.06))
            }
        }
        .buttonStyle(.plain)
        .frame(width: 86, height: 24)
        .contentShape(Rectangle())
        .disabled(updater.isChecking || updater.isDownloading || updater.installing)
        .help(updater.isChecking ? "Checking for Updates" : "Check for Updates")
        .animation(.snappy(duration: 0.18), value: updater.isChecking)
        .animation(.snappy(duration: 0.18), value: updater.lastCheckCompletedAt)
    }

    private var updateCheckButtonTitle: String {
        if updater.isChecking { return "Checking" }
        if updater.lastError != nil { return "Failed" }
        if updater.isUpToDate && updater.lastCheckCompletedAt != nil { return "Up to date" }
        return "Check"
    }

    private var updateCheckButtonForeground: Color {
        if updater.isChecking { return Color(nsColor: .tertiaryLabelColor) }
        if updater.lastError != nil { return .red }
        if updater.isUpToDate && updater.lastCheckCompletedAt != nil { return .green }
        return .secondary
    }

    @ViewBuilder
    private var updateStatusText: some View {
        if updater.isChecking {
            Text("Checking for updates...")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        } else if let error = updater.lastError {
            Text(error)
                .font(.system(size: 10))
                .foregroundStyle(.red)
        } else if updater.updateAvailable, let latest = updater.latestVersion {
            Text("Version \(latest) available")
                .font(.system(size: 10))
                .foregroundStyle(.orange)
        } else if updater.isUpToDate && updater.lastCheckCompletedAt != nil {
            Text("Up to date")
                .font(.system(size: 10))
                .foregroundStyle(.green)
        }
    }

    // MARK: - Refresh Interval Row

    private func refreshIntervalRow() -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "timer")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(.secondary)
                .frame(width: 20, alignment: .center)

            VStack(alignment: .leading, spacing: 1) {
                Text("Menu Bar Refresh")
                    .font(.system(size: 12, weight: .medium))
                Text("Refresh live metrics when the panel is closed")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Picker("Menu bar refresh interval", selection: $settings.menuBarRefreshInterval) {
                ForEach(MenuBarRefreshInterval.allCases) { interval in
                    Text(interval.title).tag(interval)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(width: 86)
        }
        .padding(.vertical, 4)
    }

    // MARK: - Dock Badge Metric Row

    private func dockBadgeMetricRow(disabled: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon(for: settings.dockBadgeMetric))
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(disabled ? .tertiary : .secondary)
                .frame(width: 20, alignment: .center)

            VStack(alignment: .leading, spacing: 1) {
                Text("Badge Metric")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(disabled ? .tertiary : .primary)
                Text("CPU, RAM, Thermal, or GPU")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Picker("Dock badge metric", selection: $settings.dockBadgeMetric) {
                ForEach(DockBadgeMetric.allCases) { metric in
                    Text(metric.title).tag(metric)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(width: 86)
            .disabled(disabled)
        }
        .padding(.vertical, 4)
    }

    private func icon(for metric: DockBadgeMetric) -> String {
        switch metric {
        case .cpu:
            AppIcons.cpu
        case .ram:
            AppIcons.ram
        case .temperature:
            AppIcons.temperature
        case .gpu:
            AppIcons.gpu
        }
    }

    // MARK: - Toggle Row

    private func toggleRow(
        title: String,
        subtitle: String,
        icon: String,
        isOn: Binding<Bool>,
        disabled: Bool = false
    ) -> some View {
        Toggle(isOn: isOn) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 12, weight: .medium))
                    Text(subtitle).font(.system(size: 10)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .accessibilityLabel(title)
        .accessibilityHint(subtitle)
        .disabled(disabled)
        .padding(.vertical, 4)
    }

    // MARK: - Alert Row

    private func alertRow(
        title: String,
        subtitle: String,
        icon: String,
        isOn: Binding<Bool>,
        threshold: Binding<Double>
    ) -> some View {
        VStack(spacing: 4) {
            toggleRow(title: title, subtitle: subtitle, icon: icon, isOn: isOn)
            if isOn.wrappedValue {
                ThresholdSlider(title: title, threshold: threshold)
                    .padding(.leading, 30)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.snappy(duration: 0.18), value: isOn.wrappedValue)
    }
}

private struct ThresholdSlider: View {
    let title: String
    @Binding var threshold: Double
    @State private var draft: Double?
    @State private var editing = false

    var body: some View {
        HStack(spacing: 8) {
            Slider(value: Binding(
                get: { draft ?? threshold },
                set: { value in
                    if editing { draft = value } else { threshold = value }
                }
            ), in: 5...100, step: 5) {
                Text("\(title) threshold")
            } onEditingChanged: { changing in
                editing = changing
                if !changing { commit() }
            }
            .labelsHidden()
            .controlSize(.small)
            .accessibilityValue("\(Int(draft ?? threshold)) percent")
            Text("\(Int(draft ?? threshold))%")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 32, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .onDisappear { commit() }
    }

    private func commit() {
        if let draft { threshold = draft }
        draft = nil
    }
}
