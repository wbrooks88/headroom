import Foundation
import Darwin
import Metal

/// The kernel's own memory pressure level, the same signal behind Activity Monitor's pressure graph.
enum MemoryPressure: Int {
    case unknown = 0
    case normal = 1
    case warning = 2
    case critical = 4

    var label: String {
        switch self {
        case .unknown: return "Unknown"
        case .normal: return "Normal"
        case .warning: return "Warning"
        case .critical: return "Critical"
        }
    }

    var symbol: String {
        switch self {
        case .unknown, .normal: return "memorychip"
        case .warning: return "exclamationmark.triangle"
        case .critical: return "exclamationmark.octagon"
        }
    }
}

struct MemorySnapshot {
    var totalBytes: Int64 = Int64(ProcessInfo.processInfo.physicalMemory)
    /// Activity Monitor's "App Memory": internal pages minus purgeable pages.
    var appBytes: Int64 = 0
    /// Wired memory. On Apple silicon this includes GPU (Metal) allocations, where model weights live.
    var wiredBytes: Int64 = 0
    /// Memory occupied by the compressor.
    var compressedBytes: Int64 = 0
    /// File-backed and purgeable pages macOS can reclaim at once.
    var cachedBytes: Int64 = 0
    var swapUsedBytes: Int64 = 0
    /// Running totals of pages swapped in and out since boot. Their change over time is the swap rate.
    var swapInPages: UInt64 = 0
    var swapOutPages: UInt64 = 0
    var pageSize: Int64 = 16_384
    var pressure: MemoryPressure = .unknown
    /// Most memory the GPU may wire for Metal.
    var gpuCeilingBytes: Int64 = 0
    /// True when `iogpu.wired_limit_mb` has been raised by hand.
    var gpuLimitOverridden = false

    /// Activity Monitor's "Memory Used" = App + Wired + Compressed.
    var usedBytes: Int64 { appBytes + wiredBytes + compressedBytes }
    var freeBytes: Int64 { max(0, totalBytes - usedBytes - cachedBytes) }
}

enum MemoryMonitor {
    /// Metal's recommended working-set size. Read once; it doesn't change while the app runs.
    private static let metalCeilingBytes: Int64 = {
        guard let device = MTLCreateSystemDefaultDevice() else { return 0 }
        return Int64(device.recommendedMaxWorkingSetSize)
    }()

    static func read() -> MemorySnapshot {
        var snapshot = MemorySnapshot()

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }

        if result == KERN_SUCCESS {
            let page = Int64(vm_kernel_page_size)
            let internalPages = Int64(stats.internal_page_count)
            let purgeablePages = Int64(stats.purgeable_count)
            snapshot.appBytes = max(0, internalPages - purgeablePages) * page
            snapshot.wiredBytes = Int64(stats.wire_count) * page
            snapshot.compressedBytes = Int64(stats.compressor_page_count) * page
            snapshot.cachedBytes = (Int64(stats.external_page_count) + purgeablePages) * page
            snapshot.swapInPages = UInt64(stats.swapins)
            snapshot.swapOutPages = UInt64(stats.swapouts)
            snapshot.pageSize = page
        }

        snapshot.pressure = MemoryPressure(rawValue: Int(sysctlInteger("kern.memorystatus_vm_pressure_level") ?? 0)) ?? .unknown
        snapshot.swapUsedBytes = swapUsedBytes()

        if let limitMB = sysctlInteger("iogpu.wired_limit_mb"), limitMB > 0 {
            snapshot.gpuCeilingBytes = limitMB * 1_048_576
            snapshot.gpuLimitOverridden = true
        } else {
            snapshot.gpuCeilingBytes = metalCeilingBytes
        }
        return snapshot
    }

    /// Reads an integer sysctl of either 32 or 64 bits.
    static func sysctlInteger(_ name: String) -> Int64? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        if size == MemoryLayout<Int32>.size {
            return Int64(Int32(truncatingIfNeeded: value))
        }
        return value
    }

    private static func swapUsedBytes() -> Int64 {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return 0 }
        return Int64(usage.xsu_used)
    }
}
