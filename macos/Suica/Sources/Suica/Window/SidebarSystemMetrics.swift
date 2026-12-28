import SuicaCore
import SwiftUI

struct SidebarSystemMetrics: View {
    let openSystem: () -> Void
    @State private var windowVisible = true
    @State private var cpuUsage: Double?
    @State private var vitals: SystemVitals?
    @State private var health: HardwareHealth?

    var body: some View {
        Button(action: openSystem) {
            VStack(spacing: 4) {
                metric(Copy.cpu, symbol: "cpu", value: cpuUsage.map(Copy.percent))
                metric(Copy.ram, symbol: "memorychip", value: vitals?.memory.map { Copy.memoryBytes($0.used) })
                metric(Copy.fanSpeed, symbol: "fan", value: fanSpeed)
                healthMetric(
                    Copy.driveHealth, symbol: "internaldrive", level: health?.drive?.level,
                    share: health?.drive?.lifeLeft)
                // Hidden on a Mac without a battery.
                if let battery = health?.battery {
                    healthMetric(
                        Copy.batteryHealth, symbol: "battery.100percent", level: battery.level,
                        share: battery.maximumCapacity)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Copy.openSection(WindowSection.system.title))
        .accessibilityHint(Text(Copy.openSection(WindowSection.system.title)))
        .background(WindowVisibility { windowVisible = $0 })
        .task(id: windowVisible) {
            guard windowVisible else { return }
            await sample()
        }
        .task(id: windowVisible) {
            guard windowVisible else { return }
            // The sidebar stays up for days; health changes over weeks.
            while !Task.isCancelled {
                let next = await SystemReader.readHealth()
                guard !Task.isCancelled else { return }
                health = next.keeping(health)
                do { try await Task.sleep(for: .seconds(3600)) } catch { return }
            }
        }
    }

    private func healthMetric(_ title: String, symbol: String, level: HealthLevel?, share: Double?) -> some View {
        let isBad = level == .attention || level == .failing
        return metric(
            title, symbol: symbol, value: level.flatMap { Copy.healthShort($0, share: share) },
            alert: isBad ? level?.color : nil)
    }

    private var fanSpeed: String? {
        guard let speeds = vitals?.fanRPM else { return nil }
        return speeds.isEmpty ? Copy.fanless : Copy.fanRPM(speeds)
    }

    private func metric(_ title: String, symbol: String, value: String?, alert: Color? = nil) -> some View {
        HStack(spacing: 5) {
            Label(title, systemImage: symbol)
            Spacer(minLength: 0)
            Text(value ?? "—")
                .monospacedDigit()
                .fontWeight(alert == nil ? nil : .semibold)
                .foregroundStyle(alert.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
                .accessibilityLabel(Text(value ?? Copy.readingUnavailable))
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private func sample() async {
        var previousCPU: CPUTicks?
        while !Task.isCancelled {
            let next = await SystemReader.readVitals()
            guard !Task.isCancelled else { return }
            cpuUsage = previousCPU.flatMap { old in next.cpu.map { SystemMath.cpuUsage(from: old, to: $0) } }
            previousCPU = next.cpu
            vitals = next
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
    }
}
