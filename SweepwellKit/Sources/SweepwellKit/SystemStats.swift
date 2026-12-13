import Foundation
import Darwin
import IOKit.ps

public struct SystemSnapshot: Sendable {
    /// 0…1 across all cores since the previous sample.
    public var cpuUsage: Double = 0
    public var memoryUsed: Int64 = 0
    public var memoryTotal: Int64 = 0
    /// Bytes held by the memory compressor; a rising share means memory pressure.
    public var memoryCompressed: Int64 = 0
    /// Not in use at all, and file copies macOS keeps in RAM to speed up the next read.
    public var memoryFree: Int64 = 0
    public var memoryCachedFiles: Int64 = 0
    public var diskTotal: Int64 = 0
    /// Includes purgeable space macOS frees on demand, matching Finder's "available".
    public var diskAvailable: Int64 = 0
    public var batteryLevel: Double?
    public var batteryCharging = false
    public var uptime: TimeInterval = 0
    public var thermalState: ProcessInfo.ThermalState = .nominal
    /// 0…1, the kernel's own view of how squeezed memory is (not the same as "used").
    public var memoryPressure: Double = 0
    /// °C, nil when the sensors are not readable on this Mac.
    public var cpuTemperature: Double?
    /// Graphics processor use, 0…1. Nil where the driver does not report it.
    public var gpuUsage: Double? { gpu?.device }
    public var gpu: GPUStats?
    /// Chip, SSD and battery temperatures; `cpuTemperature` is the hottest die sensor.
    public var temperatures: ThermalReadings?
    /// Every fan's speed and range. Empty on a Mac without fans or where the SMC is unreadable.
    public var fans: [FanReading] = []
    /// Each core's use since the previous sample, 0…1, in the kernel's core order.
    public var cpuCores: [Double] = []
    /// The share of all cores spent in apps (user) and in the kernel (system), 0…1.
    public var cpuUser: Double = 0
    public var cpuSystem: Double = 0
    /// Bytes per second over the physical network interfaces.
    public var networkIn: Double = 0
    public var networkOut: Double = 0
    /// Bytes since startup over the physical network interfaces.
    public var networkTotalIn: UInt64 = 0
    public var networkTotalOut: UInt64 = 0
    public var batteryCycles: Int?
    public var batteryHealth: Double?
    /// Truly free bytes; `diskAvailable - diskFree` is purgeable space macOS reclaims on demand.
    public var diskFree: Int64 = 0
    public var swap: SwapUsage?
    public var loadAverage: [Double] = []
    public var power = PowerDetails()
    public var link: NetworkLink?

    public init() {}

    public var diskPurgeable: Int64 { max(0, diskAvailable - diskFree) }

    /// The fan working hardest, relative to its own top speed.
    public var busiestFan: FanReading? { fans.max { $0.fraction < $1.fraction } }

    public var memoryFraction: Double { memoryTotal > 0 ? Double(memoryUsed) / Double(memoryTotal) : 0 }
    public var diskUsed: Int64 { max(0, diskTotal - diskAvailable) }
    public var diskFraction: Double { diskTotal > 0 ? Double(diskUsed) / Double(diskTotal) : 0 }
}

/// Samples machine-wide counters. CPU load is a delta between two reads, so keep one
/// sampler alive and call `sample()` on a timer.
public final class SystemSampler: @unchecked Sendable {
    private var previousTicks: (user: UInt64, system: UInt64, busy: UInt64, total: UInt64)?
    private var previousCores: [(busy: UInt64, total: UInt64)] = []
    private var previousNetwork: (counters: NetworkCounters, time: Date)?
    private var cachedBattery: (health: BatteryHealth?, time: Date)?
    private var cachedDisk: (space: DiskSpace?, time: Date)?
    private let thermal = ThermalSensors()
    private let fanSensors = FanSensors()
    private let lock = NSLock()

    public init() {}

    public func sample() -> SystemSnapshot {
        var snapshot = SystemSnapshot()
        readCPU(into: &snapshot)
        snapshot.cpuCores = coreUsage()
        readMemory(into: &snapshot)
        readDisk(into: &snapshot)
        readBattery(into: &snapshot)
        snapshot.uptime = ProcessInfo.processInfo.systemUptime
        snapshot.thermalState = ProcessInfo.processInfo.thermalState
        snapshot.memoryPressure = MemoryPressure.current() ?? snapshot.memoryFraction
        snapshot.temperatures = thermal?.readings()
        snapshot.cpuTemperature = snapshot.temperatures?.hottestDie
        snapshot.fans = fanSensors?.readings() ?? []
        snapshot.gpu = GPUStats.current()
        readNetwork(into: &snapshot)
        readBatteryHealth(into: &snapshot)
        snapshot.swap = SwapUsage.current()
        snapshot.loadAverage = LoadAverage.current()
        if snapshot.batteryLevel != nil { snapshot.power = PowerDetails.current() }
        snapshot.link = NetworkLink.current()
        return snapshot
    }

    private func readNetwork(into snapshot: inout SystemSnapshot) {
        let now = Date()
        let counters = NetworkCounters.current()
        snapshot.networkTotalIn = counters.received
        snapshot.networkTotalOut = counters.sent
        lock.withLock {
            defer { previousNetwork = (counters, now) }
            guard let previous = previousNetwork else { return }
            let elapsed = now.timeIntervalSince(previous.time)
            // Counters restart when an interface is re-created; never report that as traffic.
            guard elapsed > 0.2, counters.received >= previous.counters.received,
                  counters.sent >= previous.counters.sent else { return }
            snapshot.networkIn = Double(counters.received - previous.counters.received) / elapsed
            snapshot.networkOut = Double(counters.sent - previous.counters.sent) / elapsed
        }
    }

    /// Cycle count and capacity move over weeks, so one registry read a minute is plenty.
    private func readBatteryHealth(into snapshot: inout SystemSnapshot) {
        let health: BatteryHealth? = lock.withLock {
            if let cached = cachedBattery, Date().timeIntervalSince(cached.time) < 60 { return cached.health }
            let fresh = BatteryHealth.current()
            cachedBattery = (fresh, Date())
            return fresh
        }
        snapshot.batteryCycles = health?.cycleCount
        snapshot.batteryHealth = health?.capacity
    }

    private func readCPU(into snapshot: inout SystemSnapshot) {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }
        let user = UInt64(info.cpu_ticks.0), system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2), nice = UInt64(info.cpu_ticks.3)
        let busy = user + system + nice
        let total = busy + idle
        lock.withLock {
            defer { previousTicks = (user + nice, system, busy, total) }
            guard let previous = previousTicks, total > previous.total else { return }
            let span = Double(total - previous.total)
            snapshot.cpuUsage = Double(busy &- previous.busy) / span
            snapshot.cpuUser = Double((user + nice) &- previous.user) / span
            snapshot.cpuSystem = Double(system &- previous.system) / span
        }
    }

    private func coreUsage() -> [Double] {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return [] }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)) }
        let states = Int(CPU_STATE_MAX)
        let current: [(busy: UInt64, total: UInt64)] = (0..<Int(cpuCount)).map { core in
            let base = core * states
            let user = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            let system = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            let nice = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
            let idle = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
            return (user + system + nice, user + system + nice + idle)
        }
        return lock.withLock {
            defer { previousCores = current }
            guard previousCores.count == current.count else { return [] }
            return zip(current, previousCores).map { now, before in
                now.total > before.total ? min(1, Double(now.busy &- before.busy) / Double(now.total - before.total)) : 0
            }
        }
    }

    private func readMemory(into snapshot: inout SystemSnapshot) {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        snapshot.memoryTotal = Int64(ProcessInfo.processInfo.physicalMemory)
        guard result == KERN_SUCCESS else { return }
        let page = Int64(vm_kernel_page_size)
        // Activity Monitor's "Memory Used": app memory + wired + compressed.
        let app = Int64(stats.internal_page_count) - Int64(stats.purgeable_count)
        let wired = Int64(stats.wire_count)
        let compressed = Int64(stats.compressor_page_count)
        snapshot.memoryUsed = max(0, app + wired + compressed) * page
        snapshot.memoryCompressed = compressed * page
        snapshot.memoryFree = Int64(stats.free_count + stats.speculative_count) * page
        snapshot.memoryCachedFiles = Int64(stats.external_page_count) * page
    }

    /// "Available for important usage" makes the system tally purgeable space, which is by far
    /// the costliest reading here, and free space does not move second to second.
    private func readDisk(into snapshot: inout SystemSnapshot) {
        let space: DiskSpace? = lock.withLock {
            if let cached = cachedDisk, Date().timeIntervalSince(cached.time) < 20 { return cached.space }
            return nil
        } ?? {
            let fresh = DiskSpace.startupVolume()
            lock.withLock { cachedDisk = (fresh, Date()) }
            return fresh
        }()
        guard let space else { return }
        snapshot.diskTotal = space.total
        snapshot.diskAvailable = space.available
        snapshot.diskFree = space.free
    }

    private func readBattery(into snapshot: inout SystemSnapshot) {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return }
        for source in sources {
            guard let info = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  (info[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let current = info[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = info[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
            snapshot.batteryLevel = Double(current) / Double(maximum)
            snapshot.batteryCharging = (info[kIOPSIsChargingKey] as? Bool) ?? false
        }
    }
}

public struct ProcessSample: Identifiable, Hashable, Sendable {
    public var id: Int32 { pid }
    public let pid: Int32
    public let name: String
    public let executablePath: String
    /// Percent of one core, as `ps` reports it.
    public let cpu: Double
    public let memory: Int64

    /// The enclosing .app bundle, when the process belongs to one.
    public var appBundleURL: URL? {
        guard let range = executablePath.range(of: ".app/") else { return nil }
        return URL(fileURLWithPath: String(executablePath[..<range.lowerBound]) + ".app")
    }
}

public enum ProcessList {
    public static func sample() -> [ProcessSample] {
        guard let output = Shell.run("/bin/ps", ["-Axo", "pid=,pcpu=,rss=,comm="]).output else { return [] }
        return output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard fields.count == 4, let pid = Int32(fields[0]), let cpu = Double(fields[1]),
                  let rssKB = Int64(fields[2]) else { return nil }
            let path = String(fields[3])
            return ProcessSample(pid: pid, name: (path as NSString).lastPathComponent,
                                 executablePath: path, cpu: cpu, memory: rssKB * 1024)
        }
    }
}

/// The processor as built: its name and its kinds of cores. Fixed for the life of the Mac.
public enum CPUTopology {
    public struct Level: Sendable, Hashable {
        /// "Performance", "Efficiency", or "Super" on chips that name it so.
        public let name: String
        public let cores: Int
    }

    public static let chip: String = sysctlString("machdep.cpu.brand_string") ?? "Processor"
    public static let cores: Int = ProcessInfo.processInfo.activeProcessorCount

    public static let levels: [Level] = {
        guard let count = sysctlInt("hw.nperflevels"), count > 0 else { return [] }
        return (0..<count).compactMap { index in
            guard let cores = sysctlInt("hw.perflevel\(index).logicalcpu"), cores > 0 else { return nil }
            return Level(name: sysctlString("hw.perflevel\(index).name") ?? "Level \(index)", cores: cores)
        }
    }()

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? Int(value) : nil
    }
}
