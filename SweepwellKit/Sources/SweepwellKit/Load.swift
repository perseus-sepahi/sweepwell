import Foundation
import IOKit

/// How hard something is working, in four steps: green, yellow, orange, red.
public enum LoadLevel: Int, Comparable, Sendable, CaseIterable {
    case calm, busy, heavy, critical

    public static func < (a: LoadLevel, b: LoadLevel) -> Bool { a.rawValue < b.rawValue }

    /// Processor or graphics use, 0…1.
    public static func usage(_ fraction: Double) -> LoadLevel {
        switch fraction {
        case ..<0.5: .calm
        case ..<0.75: .busy
        case ..<0.9: .heavy
        default: .critical
        }
    }

    /// Memory pressure, 0…1 (macOS's own measure, not how much RAM is filled: macOS keeps RAM
    /// full on purpose).
    public static func memory(_ pressure: Double) -> LoadLevel {
        switch pressure {
        case ..<0.6: .calm
        case ..<0.75: .busy
        case ..<0.9: .heavy
        default: .critical
        }
    }

    /// Processor die temperature in °C. Apple silicon is designed to run warm under load and
    /// slows itself down near 100 °C.
    public static func temperature(_ celsius: Double) -> LoadLevel {
        switch celsius {
        case ..<60: .calm
        case ..<75: .busy
        case ..<90: .heavy
        default: .critical
        }
    }

    public var word: String {
        switch self {
        case .calm: "Calm"
        case .busy: "Busy"
        case .heavy: "Heavy"
        case .critical: "Maxed"
        }
    }
}

/// Graphics processor use, from the GPU driver's own statistics (no privileges needed).
public enum GPUUsage {
    public static func current() -> Double? { GPUStats.current()?.device }
}

/// What the graphics driver reports about itself, every sample.
public struct GPUStats: Sendable, Equatable {
    /// 0…1: the share of time the GPU was doing anything.
    public var device: Double
    /// 0…1: shading and drawing, and the geometry (tiling) stage that feeds it.
    public var renderer: Double?
    public var tiler: Double?
    /// Unified memory the GPU holds right now, in bytes.
    public var memoryInUse: Int64?
    /// "Apple M5 Max" and its graphics core count; fixed for the life of the Mac.
    public var model: String?
    public var cores: Int?

    public static func current() -> GPUStats? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var best: GPUStats?
        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer { IOObjectRelease(service); service = IOIteratorNext(iterator) }
            guard let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
                  let percent = (stats["Device Utilization %"] as? NSNumber)?.doubleValue else { continue }
            func fraction(_ key: String) -> Double? {
                (stats[key] as? NSNumber).map { min(100, max(0, $0.doubleValue)) / 100 }
            }
            func property<T>(_ key: String) -> T? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? T
            }
            let reading = GPUStats(device: min(100, max(0, percent)) / 100,
                                   renderer: fraction("Renderer Utilization %"), tiler: fraction("Tiler Utilization %"),
                                   memoryInUse: (stats["In use system memory"] as? NSNumber)?.int64Value,
                                   model: property("model"), cores: (property("gpu-core-count") as NSNumber?)?.intValue)
            if reading.device >= best?.device ?? -1 { best = reading }
        }
        return best
    }
}

/// GPU time per process, from the driver's per-client accounting: each Metal or OpenGL
/// connection lists the GPU time it has used. Readable without privileges.
public enum GPUClients {
    /// Nanoseconds of GPU time used so far, by process.
    public static func accumulatedTime() -> [Int32: UInt64] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iterator) }
        var totals: [Int32: UInt64] = [:]
        var accelerator = IOIteratorNext(iterator)
        while accelerator != 0 {
            defer { IOObjectRelease(accelerator); accelerator = IOIteratorNext(iterator) }
            var children: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &children) == KERN_SUCCESS else { continue }
            var client = IOIteratorNext(children)
            while client != 0 {
                defer { IOObjectRelease(client); client = IOIteratorNext(children) }
                guard let creator = IORegistryEntryCreateCFProperty(client, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0)?
                        .takeRetainedValue() as? String,
                      let pid = pid(in: creator),
                      let usage = IORegistryEntryCreateCFProperty(client, "AppUsage" as CFString, kCFAllocatorDefault, 0)?
                        .takeRetainedValue() as? [[String: Any]] else { continue }
                let time = usage.reduce(UInt64(0)) { $0 + ((($1["accumulatedGPUTime"] as? NSNumber)?.uint64Value) ?? 0) }
                if time > 0 { totals[pid, default: 0] += time }
            }
            IOObjectRelease(children)
        }
        return totals
    }

    /// "pid 405, WindowServer" → 405.
    static func pid(in creator: String) -> Int32? {
        guard creator.hasPrefix("pid ") else { return nil }
        return Int32(creator.dropFirst(4).prefix { $0.isNumber })
    }
}
