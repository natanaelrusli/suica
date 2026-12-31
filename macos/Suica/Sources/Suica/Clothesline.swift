import SuicaCore
import SwiftUI

/// *Jemuran*: the last copies hung on a clothesline, newest first. A new one drops onto the line, which dips and
/// springs back while everything on it swings. Every movement ends by itself: a loop would redraw all day.
struct Clothesline: View {
    /// The line is for the latest; the page lists the rest.
    static let shown = 15

    let clips: [Clip]
    var selected: Clip.ID?
    var card = CGSize(width: 136, height: 118)
    /// Bamboo poles between the spans; without them the line fades out at its ends.
    var hasPoles = true
    var pick: ((Clip) -> Void)?
    @State private var strung = false
    @State private var sag = Self.rest
    @Environment(\.motionLevel) private var motion

    private static let rest: CGFloat = 16
    private static let top: CGFloat = 14
    private static let gap: CGFloat = 16

    var body: some View {
        GeometryReader { proxy in
            let step = card.width + Self.gap
            let width = max(proxy.size.width, CGFloat(clips.count) * step + 2 * Self.gap)
            // One span while empty: a pole in the middle would stand in the words there.
            let spans = clips.isEmpty ? 1 : max((width / 620).rounded(), 1)
            ScrollViewReader { scroller in
                ScrollView(.horizontal, showsIndicators: false) {
                    ZStack(alignment: .topLeading) {
                        if hasPoles {
                            ForEach(0...Int(spans), id: \.self) { pole in
                                Pole().offset(x: min(CGFloat(pole) * width / spans, width - Pole.width))
                            }
                        }
                        Rope(sag: sag, spans: spans, top: Self.top)
                            .trim(from: 0, to: strung ? 1 : 0)
                            .stroke(Color(hex: 0xB08A5B), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .shadow(color: .black.opacity(0.2), radius: 1, y: 1)
                            .mask { fade }
                        if strung {
                            ForEach(Array(clips.enumerated()), id: \.element.id) { index, clip in
                                let x = Self.gap * 1.5 + CGFloat(index) * step
                                HangingClip(
                                    clip: clip, size: card, isSelected: clip.id == selected, delay: Double(min(index, 8)) * 0.05,
                                    newest: clips.first?.id, pick: pick
                                )
                                .offset(x: x, y: Self.top + Rope.dip(at: (x + card.width / 2) / width, sag: sag, spans: spans) - 7)
                                .transition(arrival)
                                .id(clip.id)
                            }
                        }
                    }
                    .frame(width: width, height: proxy.size.height, alignment: .topLeading)
                }
                .scrollDisabled(width <= proxy.size.width)
                .onChange(of: selected) { _, id in
                    guard let id else { return }
                    withMotion(Motion.content, motion) { scroller.scrollTo(id) }
                }
            }
        }
        .animation(Motion.animation(.spring(duration: 0.45, bounce: 0.3), motion), value: clips.map(\.id))
        .task { withMotion(.easeOut(duration: 0.35), motion) { strung = true } }
        .onChange(of: clips.first?.id) { old, new in if new != nil, new != old { dip() } }
    }

    private var fade: some View {
        LinearGradient(
            stops: hasPoles
                ? [.init(color: .black, location: 0)]
                : [.init(color: .clear, location: 0), .init(color: .black, location: 0.12), .init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
            startPoint: .leading, endPoint: .trailing)
    }

    private var arrival: AnyTransition {
        switch motion {
        case .full:
            .asymmetric(
                insertion: .offset(y: -card.height).combined(with: .opacity),
                removal: .offset(y: 50).combined(with: .opacity))
        case .reduced: .opacity
        case .off: .identity
        }
    }

    /// The weight of the new clip pulls the line down, and it springs back.
    private func dip() {
        guard motion == .full else { return }
        withAnimation(.easeOut(duration: 0.18).delay(0.12)) {
            sag = Self.rest + 14
        } completion: {
            withAnimation(.interpolatingSpring(stiffness: 170, damping: 7)) { sag = Self.rest }
        }
    }
}

private struct Rope: Shape {
    var sag: CGFloat
    let spans: CGFloat
    let top: CGFloat

    var animatableData: CGFloat {
        get { sag }
        set { sag = newValue }
    }

    /// How far the line hangs down at `x`, a share of its whole length.
    static func dip(at x: CGFloat, sag: CGFloat, spans: CGFloat) -> CGFloat {
        let along = (x * spans).truncatingRemainder(dividingBy: 1)
        return sag * 4 * along * (1 - along)
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let span = rect.width / spans
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + top))
        for index in 1...Int(spans) {
            let end = rect.minX + CGFloat(index) * span
            // A quadratic curve reaches half way to its control point, so this one is the parabola of `dip`.
            path.addQuadCurve(
                to: CGPoint(x: end, y: rect.minY + top), control: CGPoint(x: end - span / 2, y: rect.minY + top + 2 * sag))
        }
        return path
    }
}

private struct Pole: View {
    static let width: CGFloat = 8

    var body: some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(LinearGradient(colors: [Color(hex: 0xC9A66B), Color(hex: 0x8F6B3A)], startPoint: .leading, endPoint: .trailing))
            .overlay {
                // The joints of the bamboo.
                VStack(spacing: 0) {
                    ForEach(0..<4, id: \.self) { _ in
                        Spacer()
                        Rectangle().fill(Color(hex: 0x6E5029).opacity(0.7)).frame(height: 1.5)
                    }
                    Spacer()
                }
            }
            .frame(width: Self.width)
            .accessibilityHidden(true)
    }
}

/// One clip as a towel on two pegs. It swings from the line when it arrives, when a new one lands and under the pointer.
private struct HangingClip: View {
    let clip: Clip
    let size: CGSize
    let isSelected: Bool
    let delay: Double
    let newest: Clip.ID?
    let pick: ((Clip) -> Void)?
    @State private var swings = 0
    @State private var hovering = false
    @Environment(\.motionLevel) private var motion

    var body: some View {
        Group {
            if let pick {
                Button { pick(clip) } label: { towel }.buttonStyle(.plain).help(Copy.clipTitle(clip))
            } else {
                towel
            }
        }
        .keyframeAnimator(initialValue: 0.0, trigger: swings) { view, angle in
            view.rotationEffect(.degrees(angle), anchor: UnitPoint(x: 0.5, y: 0.05))
        } keyframes: { _ in
            let reach = hovering ? 3.0 : clip.id == newest ? 9.0 : 4.5
            CubicKeyframe(reach, duration: 0.16)
            CubicKeyframe(-reach * 0.7, duration: 0.3)
            CubicKeyframe(reach * 0.45, duration: 0.3)
            CubicKeyframe(-reach * 0.22, duration: 0.3)
            CubicKeyframe(0, duration: 0.3)
        }
        .onHover { inside in
            hovering = inside
            if inside { swing() }
        }
        .onChange(of: newest) { swing() }
        .task {
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            swing()
        }
        .accessibilityLabel(Copy.clipTitle(clip))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func swing() { if motion == .full { swings += 1 } }

    private var towel: some View {
        content
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            // Always a light cloth, so its ink is dark in both modes.
            .environment(\.colorScheme, .light)
            .background(cloth)
            .overlay(alignment: .bottom) { if clip.thumbnail == nil { stripes } }
            .clipShape(TowelShape())
            .overlay(TowelShape().stroke(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.black.opacity(0.12)), lineWidth: isSelected ? 3 : 1))
            .shadow(color: .black.opacity(0.22), radius: 4, y: 3)
            .padding(.top, 7)
            .overlay(alignment: .top) {
                HStack {
                    Peg()
                    Spacer()
                    Peg()
                }
                .padding(.horizontal, 14)
            }
            .contentShape(Rectangle())
    }

    @ViewBuilder private var content: some View {
        if let thumbnail = clip.thumbnail {
            Image(decorative: thumbnail, scale: 2).resizable().aspectRatio(contentMode: .fill)
                .frame(width: size.width, height: size.height)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
                Text(Copy.clipTitle(clip))
                    .font(.caption)
                    .multilineTextAlignment(.leading)
                    // Clear of the stripes, also on the small cards.
                    .lineLimit((size.height < 110 ? 3 : 5) - (symbol == nil ? 0 : 1))
            }
            .foregroundStyle(.black.opacity(0.85))
            .padding(.horizontal, 10)
            .padding(.top, 13)
        }
    }

    private var symbol: String? {
        // Plain text speaks for itself.
        if case .text = clip.content, clip.link == nil { return nil }
        return clip.symbol
    }

    private var cloth: Color {
        if clip.link != nil { return Color(hex: 0xD6EAFB) }
        if case .files = clip.content { return Color(hex: 0xFCE9B8) }
        return Color(hex: 0xFBF6EC)
    }

    private var stripes: some View {
        VStack(spacing: 3) {
            ForEach(0..<2, id: \.self) { _ in Rectangle().fill(.tint.opacity(0.35)).frame(height: 2.5) }
        }
        .padding(.bottom, 10)
        .accessibilityHidden(true)
    }
}

/// Straight where it is pegged, with a soft wave along the hem.
private struct TowelShape: Shape {
    func path(in rect: CGRect) -> Path {
        let hem = rect.maxY - 4
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.midX, y: rect.minY + 5))
        path.addLine(to: CGPoint(x: rect.maxX, y: hem))
        path.addCurve(
            to: CGPoint(x: rect.minX, y: hem), control1: CGPoint(x: rect.minX + rect.width * 0.66, y: hem + 10),
            control2: CGPoint(x: rect.minX + rect.width * 0.33, y: hem - 10))
        path.closeSubpath()
        return path
    }
}

private struct Peg: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(LinearGradient(colors: [Color(hex: 0xE8C48A), Color(hex: 0xBF9152)], startPoint: .top, endPoint: .bottom))
            .overlay(Rectangle().fill(.black.opacity(0.25)).frame(height: 1))
            .frame(width: 7, height: 17)
            .shadow(color: .black.opacity(0.25), radius: 1, y: 1)
            .accessibilityHidden(true)
    }
}
