import Foundation

/// System-wide memory breakdown
struct MemoryUsage: Equatable, Sendable {
    let total: UInt64       // Total physical memory
    let used: UInt64        // App-like anonymous + wired + compressed memory
    let app: UInt64
    let wired: UInt64
    let compressed: UInt64
    let free: UInt64

    static func calculated(
        total: UInt64,
        pageSize: UInt64,
        internalPages: UInt64,
        purgeablePages: UInt64,
        wiredPages: UInt64,
        compressedPages: UInt64,
        freePages: UInt64
    ) -> MemoryUsage {
        let appPages = internalPages >= purgeablePages
            ? internalPages - purgeablePages
            : 0
        let app = appPages * pageSize
        let wired = wiredPages * pageSize
        let compressed = compressedPages * pageSize
        let componentTotal = app.addingReportingOverflow(wired)
        let appAndWired = componentTotal.overflow ? UInt64.max : componentTotal.partialValue
        let usedTotal = appAndWired.addingReportingOverflow(compressed)
        let used = min(total, usedTotal.overflow ? UInt64.max : usedTotal.partialValue)

        return MemoryUsage(
            total: total,
            used: used,
            app: app,
            wired: wired,
            compressed: compressed,
            free: min(total, freePages * pageSize)
        )
    }

    var usedPercentage: Double {
        guard total > 0 else { return 0 }
        return Double(used) * 100 / Double(total)
    }
}

/// Root filesystem usage
struct DiskUsage: Equatable, Sendable {
    let total: UInt64
    let available: UInt64

    var used: UInt64 {
        total > available ? total - available : 0
    }

    var usedPercentage: Double {
        guard total > 0 else { return 0 }
        return Double(used) * 100 / Double(total)
    }
}

/// System-wide network throughput
struct NetworkUsage: Equatable, Sendable {
    let uploadSpeed: Double    // bytes per second
    let downloadSpeed: Double  // bytes per second
    let totalUploaded: UInt64  // cumulative bytes
    let totalDownloaded: UInt64

    var uploadFormatted: String {
        Formatters.formatBytesPerSecond(uploadSpeed)
    }

    var downloadFormatted: String {
        Formatters.formatBytesPerSecond(downloadSpeed)
    }
}

struct MetricPoint: Equatable {
    let time: TimeInterval
    let value: Double

    static func networkPeak(upload: [Self], download: [Self]) -> Double {
        max(upload.map(\.value).max() ?? 0, download.map(\.value).max() ?? 0, 1)
    }
}

/// Raw CPU counters sampled off the main thread, then applied on main.
struct CPUSample: Equatable, Sendable {
    struct Ticks: Equatable, Sendable {
        let user, system, idle, nice: UInt32
    }
    let cores: [Ticks]
}

/// Raw network counters sampled off the main thread, then applied on main.
struct InterfaceCounters: Equatable, Sendable {
    let bytesIn: UInt64
    let bytesOut: UInt64
}

struct NetworkSample: Equatable, Sendable {
    let interfaces: [String: InterfaceCounters]
    let timestamp: TimeInterval
}

/// Optional samples collected during one monitoring tick.
struct SystemSample: Sendable {
    let cpu: CPUSample?
    let memory: MemoryUsage?
    let disk: DiskUsage?
    let diskSampled: Bool
    let network: NetworkSample?
    let gpuUtilization: Double?
    let gpuSampled: Bool
    let thermal: ThermalCondition?
    let thermalSampled: Bool
}
