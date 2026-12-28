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

    @Test func describesTheBattery() {
        let health = BatteryHealth(level: .good, maximumCapacity: 0.87, cycles: 75)
        #expect(Copy.batteryVerdict(health.level) == "Normal")
        #expect(Copy.batteryVerdict(.attention) == "Service recommended")
        #expect(Copy.batteryFacts(health) == "75 charge cycles")
        #expect(Copy.batteryFacts(BatteryHealth(level: .good, maximumCapacity: nil, cycles: 1)) == "1 charge cycle")
    }

    @Test func describesTheDrive() {
        #expect(Copy.driveVerdict(.good) == "Healthy")
        #expect(Copy.driveAdvice(.good) == nil)
        #expect(Copy.driveAdvice(.failing) == "Back up your data now.")
        #expect(
            Copy.driveFacts(
                DriveHealth(
                    level: .good, lifeUsed: 0.03, bytesWritten: 45_175_180_288_000, celsius: 49, mediaErrors: 0))
                == "\(Copy.diskBytes(45_175_180_288_000)) written · 49 °C · No media errors")
        #expect(
            Copy.driveFacts(
                DriveHealth(level: .attention, lifeUsed: nil, bytesWritten: nil, celsius: nil, mediaErrors: 2))
                == "2 media errors")
    }

    @Test func theSidebarShowsTheShareOnlyWhileAllIsWell() {
        #expect(Copy.healthShort(.good, share: 0.97) == "97%")
        #expect(Copy.healthShort(.good, share: nil) == "Good")
        #expect(Copy.healthShort(.attention, share: 0.97) == "Check")
        #expect(Copy.healthShort(.failing, share: 0.97) == "Failing")
        #expect(Copy.healthShort(.unknown, share: 0.97) == nil)
    }

    @Test func lifeLeftNeverGoesBelowZero() {
        func left(_ used: Double?) -> Double? {
            DriveHealth(level: .good, lifeUsed: used, bytesWritten: nil, celsius: nil, mediaErrors: nil).lifeLeft
        }
        #expect(left(0.25) == 0.75)
        #expect(left(1.2) == 0)
        #expect(left(nil) == nil)
    }
}
