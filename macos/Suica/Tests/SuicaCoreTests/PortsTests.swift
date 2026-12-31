import Foundation
import Testing

@testable import SuicaCore

/// Entries as an M5 MacBook Pro reports them, with a Dell display and its hub on USB-C 2.
@Suite struct PortsTests {
    private func port(_ kind: String, _ number: Int, connected: Bool = false) -> PortParser.Entry {
        ["PortTypeDescription": kind, "PortNumber": number, "BuiltIn": true, "ConnectionActive": connected]
    }

    private func on(_ kind: String, _ number: Int, _ entry: PortParser.Entry) -> PortParser.Entry {
        entry.merging(["ParentBuiltInPortTypeDescription": kind, "ParentBuiltInPortNumber": number]) { $1 }
    }

    private func cable(_ word: [UInt8]) -> PortParser.Entry {
        let words = [[0xA8, 0x2B, 0x00, 0x18], [0x65, 0x21, 0, 0], [0, 0, 0x06, 0xE0], word].map { Data($0) }
        return on("USB-C", 2, ["Metadata": ["VDOs": words]])
    }

    private func read(
        ports: [PortParser.Entry], transports: [PortParser.Entry] = [], power: [PortParser.Entry] = [],
        cables: [PortParser.Entry] = [], sockets: [PortParser.Entry] = [],
        usb: [(entry: PortParser.Entry, port: String?)] = [], thunderbolt: [(entry: PortParser.Entry, socket: String)] = []
    ) -> PortsReadout {
        PortParser.readout(
            ports: ports, transports: transports, powerSources: power, cables: cables, sockets: sockets, usb: usb,
            thunderbolt: thunderbolt,
            displayMode: { $0 == 41586 && $1 == 7 ? DisplayMode(width: 3840, height: 2160, hertz: 60) : nil })
    }

    @Test func aDisplayWithAHubThatChargesTheMac() throws {
        let readout = read(
            ports: [port("USB-C", 1), port("MagSafe 3", 1), port("USB-C", 2, connected: true)],
            transports: [
                on("USB-C", 2, [
                    "TransportTypeDescription": "DisplayPort", "Active": true, "ProductName": "DELL S2725QC",
                    "ProductID": 41586, "LinkRateDescription": "8.1 Gbps (HBR3)", "LaneCount": 2,
                    "Metadata": ["SerialNumber": 7],
                ]),
                on("USB-C", 1, ["TransportTypeDescription": "DisplayPort", "Active": false]),
            ],
            power: [
                on("USB-C", 2, ["PowerSourceName": "TypeC"]),
                on("USB-C", 2, ["WinningPowerSourceOption": ["Max Power (mW)": 65000, "Voltage (mV)": 20000, "Max Current (mA)": 3250]]),
            ],
            cables: [cable([0x41, 0x40, 0x08, 0x00])],
            sockets: [["Socket ID": "2", "Supported Link Speed": 12, "Current Link Speed": 0]],
            usb: [(["USB Product Name": "USB3.2 Hub", "USBSpeed": 4], "Port-USB-C@2"), (["USBSpeed": 3], nil)])

        #expect(readout.ports.map(\.id) == ["Port-USB-C@2", "Port-MagSafe 3@1", "Port-USB-C@1"])
        #expect(readout.ports.map(\.isConnected) == [true, false, false])
        let port = try #require(readout.ports.first)
        #expect(port.topMegabits == 40_000)
        #expect(
            port.devices == [
                PortDevice(
                    name: "DELL S2725QC",
                    link: .display(rate: "8.1 Gbps (HBR3)", lanes: 2, mode: DisplayMode(width: 3840, height: 2160, hertz: 60))),
                PortDevice(name: "USB3.2 Hub", link: .usb(5_000)),
            ])
        #expect(port.power == PortPower(milliwatts: 65_000, millivolts: 20_000, milliamps: 3_250))
        #expect(port.cable == PortCable(megabits: 10_000, watts: 100))
        #expect(port.isCableSlower)
        #expect(readout.others == [PortDevice(name: nil, link: .usb(480))])
    }

    @Test func aThunderboltDockAndAFastCable() throws {
        let readout = read(
            ports: [port("USB-C", 2, connected: true), port("HDMI", 2)], cables: [cable([0x43, 0x06, 0, 0])],
            sockets: [["Socket ID": "2", "Supported Link Speed": 12, "Current Link Speed": 4]],
            thunderbolt: [(["Device Model Name": "Dock"], "2")])
        let port = try #require(readout.ports.first)
        #expect(port.devices == [PortDevice(name: "Dock", link: .thunderbolt(40_000))])
        #expect(port.cable == PortCable(megabits: 40_000, watts: 240))
        #expect(!port.isCableSlower)
        // A socket number is a USB-C port's, not that of the HDMI port with the same number.
        #expect(readout.ports.last?.devices == [])
        #expect(readout.ports.last?.topMegabits == nil)
    }

    @Test func aMacThatDoesNotDescribeItsPortsStillListsItsDevices() {
        let readout = read(ports: [], usb: [(["USB Product Name": "Drive", "USBSpeed": 5], "Port-USB-C@9")])
        #expect(readout == PortsReadout(ports: [], others: [PortDevice(name: "Drive", link: .usb(10_000))]))
    }

    @Test func anIncompleteCableIdentityIsNoRating() {
        let entry = on("USB-C", 2, ["Metadata": ["VDOs": [Data([1, 2, 3, 4])]]])
        #expect(read(ports: [port("USB-C", 2)], cables: [entry]).ports.first?.cable == nil)
    }

    @Test func wordsForLinks() {
        #expect(read(ports: [port("USB-A", 2), port("HDMI", 1)]).ports.map(Copy.portName) == ["HDMI", "USB-A 2"])
        #expect(Copy.linkSpeed(480) == "480 Mb/s")
        #expect(Copy.linkSpeed(1.5) == "\(1.5.formatted()) Mb/s")
        #expect(Copy.linkSpeed(40_000) == "40 Gb/s")
        #expect(Copy.portLink(.usb(nil)) == "USB")
    }
}
