import SuicaCore
import SwiftUI

/// Each port of this Mac: what is on it, how fast each device is linked, and the power it takes in.
struct PortsCard: View {
    let readout: PortsReadout

    var body: some View {
        Card(title: Copy.physicalPorts, symbol: "cable.connector") {
            if readout.ports.isEmpty {
                Text(Copy.noPhysicalPorts).foregroundStyle(.secondary)
            } else {
                Text(Copy.physicalPortsHint).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(readout.ports) { port in
                Divider()
                PortRow(port: port)
            }
            if !readout.others.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text(Copy.otherUSBDevices).font(.callout.weight(.semibold))
                    DeviceLines(devices: readout.others)
                }
            }
        }
        .motion(value: readout)
    }
}

private struct PortRow: View {
    let port: MacPort

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(port.isConnected ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary))
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(Copy.portName(port)).font(.callout.weight(.semibold))
                    Text(port.isConnected ? Copy.portConnected : Copy.portEmpty)
                        .font(.caption)
                        .foregroundStyle(port.isConnected ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                    Spacer(minLength: 8)
                    if let top = port.topMegabits {
                        Text(Copy.upTo(top)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                DeviceLines(devices: port.devices)
                if let power = port.power {
                    Label(Copy.portPower(power), systemImage: "bolt.fill").font(.caption).foregroundStyle(.secondary)
                }
                if let cable = port.cable, cable.megabits != nil || cable.watts != nil {
                    Label(
                        Copy.portCable(cable) + (port.isCableSlower ? ", \(Copy.cableSlower)" : ""),
                        systemImage: "cable.connector.horizontal"
                    )
                    .font(.caption)
                    .foregroundStyle(port.isCableSlower ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch port.kind {
        case "SD Card": "sdcard"
        case "HDMI": "tv"
        case _ where port.kind.hasPrefix("MagSafe"): "bolt.batteryblock"
        default: "cable.connector"
        }
    }
}

private struct DeviceLines: View {
    let devices: [PortDevice]

    var body: some View {
        ForEach(devices.indices, id: \.self) { index in
            HStack(alignment: .firstTextBaseline) {
                Text(devices[index].name.map { DisplayText.clean($0, max: 80) } ?? Copy.unnamedDevice).lineLimit(1)
                Spacer(minLength: 8)
                Text(Copy.portLink(devices[index].link)).monospacedDigit().foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
            .font(.callout)
        }
    }
}
