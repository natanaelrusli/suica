import Foundation
import Testing

@testable import SuicaCore

@Suite struct HardwareHealthTests {
    // MARK: Battery

    private func battery(_ health: String) -> BatteryHealth? {
        HardwareHealthParser.battery(Data("""
            {"SPPowerDataType":[{"_name":"spbattery_information","sppower_battery_health_info":{\(health)}},
            {"_name":"sppower_information"}]}
            """.utf8))
    }

    @Test func readsTheBatteryFiguresMacOSShows() {
        let health = battery("""
            "sppower_battery_cycle_count":75,"sppower_battery_health":"Good",
            "sppower_battery_health_maximum_capacity":"87%"
            """)
        #expect(health == BatteryHealth(level: .good, maximumCapacity: 0.87, cycles: 75))
    }

    @Test(arguments: ["Fair", "Poor", "Check Battery"])
    func aBatteryMacOSDoesNotCallGoodNeedsAttention(condition: String) {
        #expect(battery("\"sppower_battery_health\":\"\(condition)\"")?.level == .attention)
    }

    @Test func aBatteryWithoutAConditionIsUnknownNotGood() {
        #expect(battery("\"sppower_battery_cycle_count\":3")?.level == .unknown)
    }

    @Test func aMacWithoutABatteryHasNoBatteryHealth() {
        #expect(HardwareHealthParser.battery(Data(#"{"SPPowerDataType":[{"_name":"sppower_information"}]}"#.utf8)) == nil)
        #expect(HardwareHealthParser.battery(Data("not json".utf8)) == nil)
    }

    // MARK: SSD

    private func drive(
        status: String = "Verified", solidState: Bool = true, _ counters: [String: Int]? = nil
    ) throws -> DriveHealth? {
        var info: [String: Any] = ["SMARTStatus": status, "SolidState": solidState]
        info["SMARTDeviceSpecificKeysMayVaryNotGuaranteed"] = counters
        return HardwareHealthParser.drive(
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0))
    }

    private let healthy = [
        "PERCENTAGE_USED": 3, "AVAILABLE_SPARE": 100, "AVAILABLE_SPARE_THRESHOLD": 99, "MEDIA_ERRORS_0": 0,
        "DATA_UNITS_WRITTEN_0": 88_232_774, "TEMPERATURE": 322,
    ]

    @Test func readsTheDriveCounters() throws {
        let health = try #require(try drive(healthy))
        #expect(health.level == .good)
        #expect(health.lifeUsed == 0.03)
        // One NVMe data unit is 1000 blocks of 512 bytes.
        #expect(health.bytesWritten == 45_175_180_288_000)
        #expect(health.celsius == 49)
        #expect(health.mediaErrors == 0)
    }

    @Test func aFailingDriveIsFailingWhateverItsCountersSay() throws {
        #expect(try drive(status: "Failing", healthy)?.level == .failing)
    }

    @Test(arguments: [("PERCENTAGE_USED", 90), ("MEDIA_ERRORS_0", 1), ("AVAILABLE_SPARE", 98)])
    func aWornDriveNeedsAttention(counter: String, value: Int) throws {
        #expect(try drive(healthy.merging([counter: value]) { $1 })?.level == .attention)
    }

    @Test func wearJustBelowTheLimitIsStillGood() throws {
        #expect(try drive(healthy.merging(["PERCENTAGE_USED": 89]) { $1 })?.level == .good)
    }

    @Test func aDriveWithoutCountersGoesByItsSMARTStatus() throws {
        #expect(try drive()?.level == .good)
        #expect(try drive()?.lifeUsed == nil)
        #expect(try drive(status: "Not Supported")?.level == .unknown)
        #expect(HardwareHealthParser.drive(Data("no".utf8)) == nil)
    }

    // MARK: Model

    @Test @MainActor func aFailedReadKeepsTheLastFigures() async {
        let good = HardwareHealth(battery: BatteryHealth(level: .good, maximumCapacity: 1, cycles: 1), drive: nil)
        let readings = Readings([good, HardwareHealth(battery: nil, drive: nil)])
        let model = SystemModel(read: { SystemReadout(time: 0) }, readHealth: { await readings.next() })
        await model.loadHealth()
        await model.loadHealth()
        #expect(model.health == good)
    }

    private actor Readings {
        private var values: [HardwareHealth]
        init(_ values: [HardwareHealth]) { self.values = values }
        func next() -> HardwareHealth { values.removeFirst() }
    }

    // MARK: Copy

    @Test func describesTheFigures() {
        #expect(
            Copy.batteryHealth(BatteryHealth(level: .good, maximumCapacity: 0.87, cycles: 75))
                == "Health normal · 87% of original capacity · 75 cycles")
        #expect(
            Copy.batteryHealth(BatteryHealth(level: .attention, maximumCapacity: nil, cycles: 1))
                == "Service recommended · 1 cycle")
        #expect(
            Copy.driveHealth(
                DriveHealth(
                    level: .good, lifeUsed: 0.03, bytesWritten: 45_175_180_288_000, celsius: 49, mediaErrors: 0))
                == "SSD healthy · 3% of rated life used · \(Copy.diskBytes(45_175_180_288_000)) written · 49 °C")
        #expect(
            Copy.driveHealth(
                DriveHealth(level: .attention, lifeUsed: 0.1, bytesWritten: nil, celsius: nil, mediaErrors: 2))
                == "SSD needs attention: back up your data · 10% of rated life used · 2 media errors")
    }
}
