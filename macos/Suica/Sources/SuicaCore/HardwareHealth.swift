import Foundation

public enum HealthLevel: Equatable, Sendable {
    case good, attention, failing
    /// The Mac gives no verdict, such as for an external drive without SMART.
    case unknown
}

/// The battery's condition as System Settings shows it.
public struct BatteryHealth: Equatable, Sendable {
    public var level: HealthLevel
    /// What a full charge holds now, as a share of when it was new, 0 to 1.
    public var maximumCapacity: Double?
    public var cycles: Int?
}

/// The start-up drive's SMART status and, where the drive reports them, its wear counters.
public struct DriveHealth: Equatable, Sendable {
    public var level: HealthLevel
    /// Share of the rated write endurance used; may pass 1 on a drive that outlives its rating.
    public var lifeUsed: Double?
    public var bytesWritten: UInt64?
    public var celsius: Int?
    /// Reads or writes the drive could not correct.
    public var mediaErrors: Int?

    public var lifeLeft: Double? { lifeUsed.map { max(1 - $0, 0) } }
}

public struct HardwareHealth: Equatable, Sendable {
    /// Nil on a Mac without a battery, or when it could not be read.
    public var battery: BatteryHealth?
    public var drive: DriveHealth?

    /// A part that could not be read keeps its last figures.
    public func keeping(_ last: HardwareHealth?) -> HardwareHealth {
        HardwareHealth(battery: battery ?? last?.battery, drive: drive ?? last?.drive)
    }
}

public enum HardwareHealthParser {
    /// `system_profiler SPPowerDataType -json`.
    public static func battery(_ output: Data) -> BatteryHealth? {
        guard let root = try? JSONSerialization.jsonObject(with: output) as? [String: Any],
            let sections = root["SPPowerDataType"] as? [[String: Any]],
            let info = sections.lazy.compactMap({ $0["sppower_battery_health_info"] as? [String: Any] }).first
        else { return nil }
        let level: HealthLevel =
            switch info["sppower_battery_health"] as? String {
            case "Good": .good
            case nil: .unknown
            default: .attention
            }
        let capacity = (info["sppower_battery_health_maximum_capacity"] as? String)
            .flatMap { Double($0.filter(\.isNumber)) }
        return BatteryHealth(
            level: level, maximumCapacity: capacity.map { $0 / 100 },
            cycles: info["sppower_battery_cycle_count"] as? Int)
    }

    /// `diskutil info -plist`. Apple does not promise the counters' names, so each may be missing.
    public static func drive(_ output: Data) -> DriveHealth? {
        guard let info = try? PropertyListSerialization.propertyList(from: output, format: nil) as? [String: Any],
            let status = info["SMARTStatus"] as? String
        else { return nil }
        let counters = info["SMARTDeviceSpecificKeysMayVaryNotGuaranteed"] as? [String: Any] ?? [:]
        func counter(_ name: String) -> Int? { counters[name] as? Int }
        let lifeUsed = counter("PERCENTAGE_USED").map { Double($0) / 100 }
        let mediaErrors = counter("MEDIA_ERRORS_0")
        let spareIsLow =
            if let spare = counter("AVAILABLE_SPARE"), let threshold = counter("AVAILABLE_SPARE_THRESHOLD") {
                spare < threshold
            } else { false }
        let level: HealthLevel =
            switch status {
            case "Verified": (lifeUsed ?? 0) >= 0.9 || (mediaErrors ?? 0) > 0 || spareIsLow ? .attention : .good
            case "Failing": .failing
            default: .unknown
            }
        return DriveHealth(
            level: level, lifeUsed: lifeUsed,
            // An NVMe data unit is 1000 blocks of 512 bytes.
            bytesWritten: counter("DATA_UNITS_WRITTEN_0").flatMap(UInt64.init(exactly:))
                .map { $0.multipliedReportingOverflow(by: 512_000) }.flatMap { $0.overflow ? nil : $0.partialValue },
            // Kelvin; 0 when the drive does not report it.
            celsius: counter("TEMPERATURE").flatMap { $0 > 0 ? $0 - 273 : nil }, mediaErrors: mediaErrors)
    }
}

extension SystemReader {
    /// Slower than a sample (a few tenths of a second) and changes over weeks, so it is read apart from it.
    @concurrent public static func readHealth() async -> HardwareHealth {
        async let battery = output("/usr/sbin/system_profiler", ["SPPowerDataType", "-json"])
        async let drive = output("/usr/sbin/diskutil", ["info", "-plist", "/"])
        return HardwareHealth(
            battery: await battery.flatMap(HardwareHealthParser.battery),
            drive: await drive.flatMap(HardwareHealthParser.drive))
    }

    private static func output(_ executable: String, _ arguments: [String]) async -> Data? {
        let invocation = Invocation(
            executable: executable, arguments: arguments,
            environment: ["LC_ALL": "C", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"], workingDirectory: "/", timeout: 15)
        guard let result = try? await ProcessRunner().run(invocation), result.exitCode == 0 else { return nil }
        return result.stdout
    }
}
