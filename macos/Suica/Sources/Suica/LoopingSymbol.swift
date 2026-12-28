import AppKit
import SwiftUI

/// A small SF Symbol that pulses or turns for as long as it shows. Core Animation runs the loop in the window server;
/// SwiftUI's own repeating symbol effects redraw in the app for every frame of the display (13% CPU, all through a
/// review).
struct LoopingSymbol: NSViewRepresentable {
    enum Loop { case pulse, spin, none }

    let name: String
    let color: Color
    var size: CGFloat = 13
    let loop: Loop

    func makeNSView(context: Context) -> SymbolLayerView { SymbolLayerView() }

    func updateNSView(_ view: SymbolLayerView, context: Context) {
        view.show(name, color: NSColor(cgColor: color.resolve(in: context.environment).cgColor) ?? .white, size: size, loop: loop)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SymbolLayerView, context: Context) -> CGSize? {
        CGSize(width: size + 6, height: size + 6)
    }
}

final class SymbolLayerView: NSView {
    /// A layer of its own: AppKit resets the anchor of a view's own layer, and the turn would go off centre.
    private let symbol = CALayer()
    private var shown: (name: String, color: NSColor, size: CGFloat)?
    private var loop = LoopingSymbol.Loop.none

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        symbol.contentsGravity = .center
        layer?.addSublayer(symbol)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ name: String, color: NSColor, size: CGFloat, loop: LoopingSymbol.Loop) {
        self.loop = loop
        if shown?.name != name || shown?.color != color || shown?.size != size {
            shown = (name, color, size)
            draw()
        }
        animate()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        symbol.frame = bounds
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        draw()
    }

    /// Core Animation drops the loop when the view leaves its window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        draw()
        animate()
    }

    private func draw() {
        guard let shown else { return }
        let scale = window?.backingScaleFactor ?? 2
        let style = NSImage.SymbolConfiguration(pointSize: shown.size, weight: .semibold)
            .applying(.init(paletteColors: [shown.color]))
        let image = NSImage(systemSymbolName: shown.name, accessibilityDescription: nil)?.withSymbolConfiguration(style)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        symbol.contentsScale = scale
        symbol.contents = image?.layerContents(forContentsScale: scale)
        CATransaction.commit()
    }

    private func animate() {
        let key = loop == .pulse ? "pulse" : "spin"
        if loop != .none, symbol.animation(forKey: key) != nil { return }
        symbol.removeAllAnimations()
        guard loop != .none, window != nil else { return }
        let animation: CABasicAnimation
        if loop == .pulse {
            animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = 1
            animation.toValue = 0.35
            animation.duration = 0.9
            animation.autoreverses = true
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        } else {
            animation = CABasicAnimation(keyPath: "transform.rotation.z")
            animation.fromValue = 0
            animation.toValue = -2 * Double.pi
            animation.duration = 1.6
        }
        animation.repeatCount = .infinity
        // Slow, small movements: a low frame rate looks the same and spares the battery.
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        symbol.add(animation, forKey: key)
    }
}
