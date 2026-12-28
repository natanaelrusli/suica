import CoreGraphics

/// Where the notch panel sits, in screen coordinates (origin bottom-left), from what the screen reports about
/// the menu bar space on either side of its notch.
public struct NotchGeometry: Equatable, Sendable {
    /// The notch itself.
    public let notch: CGRect
    /// The room for the open panel: centred on the notch, hanging from the top of the screen.
    public let expanded: CGRect

    /// The space beside the notch that the closed panel draws a figure in, on each side.
    public static let wing: CGFloat = 44
    /// The curve that joins the panel to the menu bar, on each side of the wings.
    public static let ear: CGFloat = 6
    public static let expandedSize = CGSize(width: 500, height: 540)

    /// A wing that also names what goes on: as far out as the open card, so opening it only grows downwards.
    public var wideWing: CGFloat { (expanded.width - notch.width) / 2 - Self.ear }

    /// Nil for a screen without a notch (no menu bar areas beside one, or no gap between them).
    public init?(screen: CGRect, left: CGRect?, right: CGRect?) {
        guard let left, let right, right.minX - left.maxX > 1, left.height > 0 else { return nil }
        notch = CGRect(x: left.maxX, y: screen.maxY - left.height, width: right.minX - left.maxX, height: left.height)
        // As wide as the notch plus a whole number of points on each side: a window sits on whole points, and half a
        // point off centre would show as a jump when the panel opens.
        let side = ((Self.expandedSize.width - notch.width) / 2).rounded()
        let width = min(notch.width + 2 * side, screen.width)
        let height = min(Self.expandedSize.height, screen.height)
        // Kept on the screen even for a notch that is off centre.
        let x = min(max(notch.midX - width / 2, screen.minX), screen.maxX - width)
        expanded = CGRect(x: x, y: screen.maxY - height, width: width, height: height)
    }

    /// The open panel cut down to the card it draws, `height` tall; the full room until that is known.
    public func expanded(height: CGFloat?) -> CGRect {
        guard let height, height < expanded.height else { return expanded }
        return CGRect(x: expanded.minX, y: expanded.maxY - height, width: expanded.width, height: height)
    }

    /// The closed panel: the notch alone, or widened by a wing and an ear on each side; never taller than the notch.
    public func collapsed(wing: CGFloat) -> CGRect {
        wing > 0 ? notch.insetBy(dx: -(wing + Self.ear), dy: 0) : notch
    }
}
