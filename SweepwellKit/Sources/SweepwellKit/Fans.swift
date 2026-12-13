import Foundation
import IOKit

/// One fan: how fast it spins now and the range the SMC lets it run in.
public struct FanReading: Sendable, Equatable, Identifiable {
    public var id: Int { index }
    public let index: Int
    /// Revolutions per minute right now. Apple silicon Macs stop their fans when cool, so 0 is normal.
    public let rpm: Double
    public let minimum: Double
    public let maximum: Double

    public init(index: Int, rpm: Double, minimum: Double, maximum: Double) {
        self.index = index
        self.rpm = rpm
        self.minimum = minimum
        self.maximum = maximum
    }

    /// Current speed as a share of the fastest the fan can go, 0…1.
    public var fraction: Double { maximum > 0 ? min(1, max(0, rpm / maximum)) : 0 }
    public var isSpinning: Bool { rpm >= 1 }
}

/// Reads the fans from the System Management Controller, the way `smc` tools and iStat do.
/// Reading needs no privileges (only setting speeds does). Macs without fans, such as a
/// MacBook Air, report none and `readings()` returns an empty list.
public final class FanSensors: @unchecked Sendable {
    /// `SMCParamStruct` from the SMC kernel extension: 80 bytes, laid out as in C.
    struct Parameters {
        struct Version { var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0, release: UInt16 = 0 }
        struct PowerLimit { var version: UInt16 = 0, length: UInt16 = 0, cpu: UInt32 = 0, gpu: UInt32 = 0, memory: UInt32 = 0 }
        /// C pads this to 12 bytes; Swift would place the next field right after `attributes`.
        struct KeyInfo { var size: UInt32 = 0, type: UInt32 = 0, attributes: UInt8 = 0, padding: (UInt8, UInt8, UInt8) = (0, 0, 0) }
        typealias Bytes = (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                           UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)
        var key: UInt32 = 0
        var version = Version()
        var limit = PowerLimit()
        var info = KeyInfo()
        var result: UInt8 = 0
        var status: UInt8 = 0
        var command: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: Bytes = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    }

    private static let handleStructSelector: UInt32 = 2
    private static let readKeyCommand: UInt8 = 5
    private static let readKeyInfoCommand: UInt8 = 9

    private var connection: io_connect_t = 0
    /// Fan count and speed ranges are fixed for the life of the Mac; only the speed is re-read.
    private var ranges: [(minimum: Double, maximum: Double)]?
    private let lock = NSLock()

    public init?() {
        guard MemoryLayout<Parameters>.stride == 80 else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else { return nil }
    }

    deinit { if connection != 0 { IOServiceClose(connection) } }

    /// Every fan, in the SMC's order. Empty on a Mac without fans.
    public func readings() -> [FanReading] {
        lock.lock()
        defer { lock.unlock() }
        if ranges == nil {
            let count = Int(read("FNum")?.first ?? 0)
            ranges = (0..<min(count, 8)).compactMap { index in
                guard let maximum = number("F\(index)Mx"), maximum > 0 else { return nil }
                return (number("F\(index)Mn") ?? 0, maximum)
            }
        }
        return (ranges ?? []).enumerated().map { index, range in
            FanReading(index: index, rpm: max(0, number("F\(index)Ac") ?? 0), minimum: range.minimum, maximum: range.maximum)
        }
    }

    private func number(_ key: String) -> Double? {
        guard let (type, bytes) = readTyped(key) else { return nil }
        return Self.decode(type: type, bytes: bytes)
    }

    private func read(_ key: String) -> [UInt8]? { readTyped(key)?.bytes }

    private func readTyped(_ key: String) -> (type: String, bytes: [UInt8])? {
        var request = Parameters()
        request.key = Self.code(key)
        request.command = Self.readKeyInfoCommand
        guard let info = call(&request) else { return nil }
        let size = Int(min(info.info.size, 32))
        request.info.size = info.info.size
        request.command = Self.readKeyCommand
        guard let value = call(&request) else { return nil }
        let bytes = withUnsafeBytes(of: value.bytes) { Array($0.prefix(size)) }
        return (Self.text(info.info.type), bytes)
    }

    private func call(_ input: inout Parameters) -> Parameters? {
        var output = Parameters()
        var size = MemoryLayout<Parameters>.stride
        let result = IOConnectCallStructMethod(connection, Self.handleStructSelector, &input, MemoryLayout<Parameters>.stride, &output, &size)
        return result == kIOReturnSuccess && output.result == 0 ? output : nil
    }

    /// Apple silicon reports fan speeds as little-endian floats ("flt "); Intel Macs as
    /// big-endian unsigned fixed point with two fraction bits ("fpe2").
    static func decode(type: String, bytes: [UInt8]) -> Double? {
        switch type {
        case "flt " where bytes.count == 4:
            return Double(Float(bitPattern: UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24))
        case "fpe2" where bytes.count == 2:
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4
        case "ui8 " where bytes.count == 1:
            return Double(bytes[0])
        case "ui16" where bytes.count == 2:
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        default:
            return nil
        }
    }

    static func code(_ key: String) -> UInt32 { key.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

    static func text(_ code: UInt32) -> String {
        String(bytes: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }, encoding: .ascii) ?? ""
    }
}
