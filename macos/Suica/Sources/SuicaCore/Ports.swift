import CoreGraphics
import Foundation
import IOKit

/// What a device on a port runs at. Speeds are in Mb/s: the rate the link was set up at, not the traffic on it.
public enum PortLink: Equatable, Sendable {
    case usb(Double?)
    case thunderbolt(Double?)
    /// `rate` in macOS's words, such as "8.1 Gbps (HBR3)".
    case display(rate: String?, lanes: Int?, mode: DisplayMode?)
    case card(String?)
}

public struct DisplayMode: Equatable, Sendable {
    public var width: Int
    public var height: Int
    /// 0 when the display does not say.
    public var hertz: Double
}

public struct PortDevice: Equatable, Sendable {
    /// Nil when the device does not name itself.
    public var name: String?
    public var link: PortLink
}

/// The power a port takes in, as agreed with the charger.
public struct PortPower: Equatable, Sendable {
    public var milliwatts: Int
    public var millivolts: Int
    public var milliamps: Int
}

/// What the chip in a USB-C cable says the cable can do. Many cables have none.
public struct PortCable: Equatable, Sendable {
    public var megabits: Double?
    public var watts: Int?
}

public struct MacPort: Identifiable, Equatable, Sendable {
    /// macOS's own name, such as "Port-USB-C@2".
    public var id: String
    public var kind: String
    public var number: Int
    public var isConnected: Bool
    /// The fastest link the port offers, in Mb/s; nil when macOS does not say.
    public var topMegabits: Double?
    public var devices: [PortDevice]
    public var power: PortPower?
    public var cable: PortCable?

    /// The cable is rated below what the port offers.
    public var isCableSlower: Bool {
        guard let cable = cable?.megabits, let topMegabits else { return false }
        return cable < topMegabits
    }
}

public struct PortsReadout: Equatable, Sendable {
    public var ports: [MacPort]
    /// USB devices macOS ties to no port, as on Macs that do not describe their ports.
    public var others: [PortDevice]
}

/// Turns I/O registry entries into ports. The names are Apple's and undocumented, so each one may be missing.
public enum PortParser {
    public typealias Entry = [String: Any]

    /// `usb` and `thunderbolt` devices come with the port or socket they hang from.
    public static func readout(
        ports: [Entry], transports: [Entry], powerSources: [Entry], cables: [Entry], sockets: [Entry],
        usb: [(entry: Entry, port: String?)], thunderbolt: [(entry: Entry, socket: String)],
        displayMode: (_ product: Int, _ serial: Int) -> DisplayMode?
    ) -> PortsReadout {
        let transports = Dictionary(grouping: transports.filter { $0["Active"] as? Bool == true }, by: Self.parent)
        let powerSources = Dictionary(grouping: powerSources, by: Self.parent)
        let cables = Dictionary(grouping: cables, by: Self.parent)
        let read = ports.compactMap { entry -> MacPort? in
            guard entry["BuiltIn"] as? Bool != false, let kind = entry["PortTypeDescription"] as? String,
                let number = entry["PortNumber"] as? Int
            else { return nil }
            let id = "Port-\(kind)@\(number)"
            // Thunderbolt numbers its sockets as the USB-C ports.
            let ownSockets = kind == "USB-C" ? sockets.filter { $0["Socket ID"] as? String == String(number) } : []
            let active = transports[id] ?? []
            let displays = active.filter { $0["TransportTypeDescription"] as? String == "DisplayPort" }.map {
                display($0, mode: displayMode)
            }
            let cards = active.filter { $0["TransportTypeDescription"] as? String == "SD" }.map {
                PortDevice(name: known($0["Card Type Description"]), link: .card(known($0["Speed Class Description"])))
            }
            let linkSpeed = ownSockets.compactMap { thunderboltMegabits($0["Current Link Speed"] as? Int) }.max()
            let docks = kind != "USB-C" ? [] : thunderbolt.filter { $0.socket == String(number) }.map {
                PortDevice(name: $0.entry["Device Model Name"] as? String, link: .thunderbolt(linkSpeed))
            }
            let power = (powerSources[id] ?? []).lazy.compactMap(Self.power).first
            let devices = displays + docks + usb.filter { $0.port == id }.map { usbDevice($0.entry) } + cards
            return MacPort(
                id: id, kind: kind, number: number,
                isConnected: entry["ConnectionActive"] as? Bool == true || !devices.isEmpty || power != nil,
                topMegabits: ownSockets.compactMap { thunderboltMegabits($0["Supported Link Speed"] as? Int) }.max(),
                devices: devices, power: power, cable: cables[id]?.lazy.compactMap(Self.cable).first)
        }
        let ids = Set(read.map(\.id))
        return PortsReadout(
            ports: read.sorted { ($0.isConnected ? 0 : 1, $0.kind, $0.number) < ($1.isConnected ? 0 : 1, $1.kind, $1.number) },
            others: usb.filter { $0.port.map(ids.contains) != true }.map { usbDevice($0.entry) })
    }

    /// The Mac's own port, also for a device behind a dock's.
    private static func parent(_ entry: Entry) -> String {
        "Port-\(entry["ParentBuiltInPortTypeDescription"] as? String ?? "")@\(entry["ParentBuiltInPortNumber"] as? Int ?? 0)"
    }

    private static func known(_ value: Any?) -> String? { (value as? String).flatMap { $0 == "Unknown" ? nil : $0 } }

    private static func usbDevice(_ entry: Entry) -> PortDevice {
        PortDevice(
            name: (entry["USB Product Name"] ?? entry["kUSBProductString"]) as? String,
            link: .usb(usbMegabits(entry["USBSpeed"] as? Int)))
    }

    private static func display(_ entry: Entry, mode: (Int, Int) -> DisplayMode?) -> PortDevice {
        let serial = (entry["Metadata"] as? Entry)?["SerialNumber"] as? Int ?? 0
        return PortDevice(
            name: entry["ProductName"] as? String,
            link: .display(
                rate: entry["LinkRateDescription"] as? String, lanes: entry["LaneCount"] as? Int,
                mode: (entry["ProductID"] as? Int).flatMap { mode($0, serial) }))
    }

    private static func power(_ entry: Entry) -> PortPower? {
        guard let option = entry["WinningPowerSourceOption"] as? Entry, let power = option["Max Power (mW)"] as? Int,
            power > 0
        else { return nil }
        return PortPower(
            milliwatts: power, millivolts: option["Voltage (mV)"] as? Int ?? 0,
            milliamps: option["Max Current (mA)"] as? Int ?? 0)
    }

    /// The fourth word of the cable's identity (USB Power Delivery 3.1, 6.4.4.3.1): bits 0-2 are its speed, 5-6 its
    /// current and 9-10 its voltage. Speeds are over both lanes, as a port's: a Gen 1 cable carries 5 Gb/s on each.
    private static func cable(_ entry: Entry) -> PortCable? {
        guard let words = (entry["Metadata"] as? Entry)?["VDOs"] as? [Data], words.count > 3, words[3].count == 4
        else { return nil }
        let word = words[3].reversed().reduce(0) { $0 << 8 | Int($1) }
        let megabits: Double? = [0: 480, 1: 10_000, 2: 20_000, 3: 40_000, 4: 80_000][word & 7]
        let amps = [1: 3, 2: 5][word >> 5 & 3]
        return PortCable(megabits: megabits, watts: amps.map { $0 * [20, 30, 40, 48][word >> 9 & 3] })
    }

    /// IOKit's `tIOUSBHostConnectionSpeed`.
    private static func usbMegabits(_ code: Int?) -> Double? {
        code.flatMap { [1: 12, 2: 1.5, 3: 480, 4: 5_000, 5: 10_000, 6: 20_000][$0] }
    }

    /// Bits for the generations a link supports or runs at, both lanes together: 8 is 20 Gb/s, 4 is 40 and 2 is 80.
    private static func thunderboltMegabits(_ bits: Int?) -> Double? {
        guard let bits else { return nil }
        return bits & 2 != 0 ? 80_000 : bits & 4 != 0 ? 40_000 : bits & 8 != 0 ? 20_000 : nil
    }
}

extension SystemReader {
    /// What is on each of this Mac's ports, from the I/O registry; no extra permissions needed.
    @concurrent public static func readPorts() async -> PortsReadout {
        PortParser.readout(
            ports: entries("IOPort", properties), transports: entries("IOPortTransportState", properties),
            powerSources: entries("IOPortFeaturePowerSource", properties),
            cables: entries("IOPortTransportComponentCCUSBPDSOPp", properties),
            sockets: entries("IOThunderboltPort", properties).filter { $0["Socket ID"] != nil },
            usb: entries("IOUSBHostDevice") { device in
                properties(device).map { ($0, inherited("UsbIOPort", device).map { ($0 as NSString).lastPathComponent }) }
            },
            thunderbolt: entries("IOThunderboltSwitch") { device in
                // The Mac's own controller hangs from no socket.
                guard let socket = inherited("Socket ID", device), let entry = properties(device) else { return nil }
                return (entry, socket)
            },
            displayMode: displayMode)
    }

    private static func entries<T>(_ name: String, _ read: (io_registry_entry_t) -> T?) -> [T] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(name), &iterator) == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iterator) }
        var found: [T] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            if let value = read(entry) { found.append(value) }
        }
        return found
    }

    private static func properties(_ entry: io_registry_entry_t) -> [String: Any]? {
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(entry, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS
        else { return nil }
        return properties?.takeRetainedValue() as? [String: Any]
    }

    /// The nearest value of `key` on the way up from `entry`.
    private static func inherited(_ key: String, _ entry: io_registry_entry_t) -> String? {
        IORegistryEntrySearchCFProperty(
            entry, kIOServicePlane, key as CFString, kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? String
    }

    private static func displayMode(product: Int, serial: Int) -> DisplayMode? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return nil }
        let same = ids.prefix(Int(count)).filter {
            Int(CGDisplayModelNumber($0)) == product && Int(CGDisplaySerialNumber($0)) == serial
        }
        // Two of the same display without serial numbers cannot be told apart.
        guard same.count == 1, let mode = CGDisplayCopyDisplayMode(same[0]) else { return nil }
        return DisplayMode(width: mode.pixelWidth, height: mode.pixelHeight, hertz: mode.refreshRate)
    }
}
