import AppKit

struct MenuBarMetricSegment: Equatable, Identifiable {
    let id: String
    let symbolName: String
    let text: String
    let width: CGFloat

    var spokenValue: String {
        let label = ["cpu": "CPU", "ram": "Memory", "disk": "Disk", "network": "Network",
                     "gpu": "GPU", "temp": "Thermal state"][id] ?? id
        let value = text.replacingOccurrences(of: "↑", with: "upload ")
            .replacingOccurrences(of: "↓", with: "download ")
            .replacingOccurrences(of: "--", with: "unavailable")
        return "\(label) \(value)"
    }
}

@MainActor
enum MenuBarDisplay {
    static let statusHeight: CGFloat = 22
    static let horizontalPadding: CGFloat = 2
    static let iconOnlyWidth: CGFloat = 22
    static let metricIconWidth: CGFloat = 14
    static let iconTextSpacing: CGFloat = 2
    static let segmentSpacing: CGFloat = 6
    static let metricIconPointSize: CGFloat = 12
    static let metricTextPointSize: CGFloat = 12

    static let metricFont = NSFont.monospacedSystemFont(
        ofSize: metricTextPointSize,
        weight: .medium
    )

    static func showIconOnly(
        iconOnly: Bool,
        showCPU: Bool,
        showRAM: Bool,
        showDisk: Bool,
        showDiskFree: Bool,
        showNetwork: Bool,
        showGPU: Bool,
        showTemperature: Bool
    ) -> Bool {
        iconOnly || (!showCPU && !showRAM && !showDisk && !showDiskFree && !showNetwork && !showGPU && !showTemperature)
    }

    static func metricSegments(
        iconOnly: Bool,
        showCPU: Bool,
        showRAM: Bool,
        showDisk: Bool,
        showDiskFree: Bool,
        showNetwork: Bool,
        showGPU: Bool,
        showTemperature: Bool,
        cpu: String,
        ram: String,
        disk: String,
        diskFree: String,
        net: String,
        gpu: String,
        temp: String
    ) -> [MenuBarMetricSegment] {
        guard !showIconOnly(
            iconOnly: iconOnly,
            showCPU: showCPU,
            showRAM: showRAM,
            showDisk: showDisk,
            showDiskFree: showDiskFree,
            showNetwork: showNetwork,
            showGPU: showGPU,
            showTemperature: showTemperature
        ) else { return [] }

        var segments: [MenuBarMetricSegment] = []
        if showCPU {
            segments.append(MenuBarMetricSegment(
                id: "cpu", symbolName: AppIcons.cpu, text: cpu,
                width: textSegmentWidth(for: cpu)
            ))
        }
        if showRAM {
            segments.append(MenuBarMetricSegment(
                id: "ram", symbolName: AppIcons.ram, text: ram,
                width: textSegmentWidth(for: ram)
            ))
        }
        if showDisk || showDiskFree {
            let text = [showDisk ? disk : nil, showDiskFree ? diskFree : nil]
                .compactMap { $0 }
                .joined(separator: " ")
            segments.append(MenuBarMetricSegment(
                id: "disk", symbolName: AppIcons.disk, text: text,
                width: textSegmentWidth(for: text)
            ))
        }
        if showNetwork {
            segments.append(MenuBarMetricSegment(
                id: "network", symbolName: AppIcons.network, text: net,
                width: textSegmentWidth(for: net)
            ))
        }
        if showGPU {
            segments.append(MenuBarMetricSegment(
                id: "gpu", symbolName: AppIcons.gpu, text: gpu,
                width: textSegmentWidth(for: gpu)
            ))
        }
        if showTemperature {
            segments.append(MenuBarMetricSegment(
                id: "temp", symbolName: AppIcons.temperature, text: temp,
                width: textSegmentWidth(for: temp)
            ))
        }
        return segments
    }

    static func textSegmentWidth(for text: String) -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [.font: metricFont]
        let textWidth = (text as NSString).size(withAttributes: attrs).width
        return ceil(metricIconWidth + iconTextSpacing + textWidth)
    }

    static func contentWidth(for segments: [MenuBarMetricSegment]) -> CGFloat {
        guard !segments.isEmpty else { return iconOnlyWidth }

        let segmentWidths = segments.reduce(CGFloat.zero) { $0 + $1.width }
        let spacings = CGFloat(max(segments.count - 1, 0)) * segmentSpacing
        return ceil(segmentWidths + spacings + (horizontalPadding * 2))
    }
}
