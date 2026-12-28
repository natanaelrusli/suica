import CoreGraphics
import Testing

@testable import SuicaCore

// A 14-inch MacBook Pro at its default scale.
private let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
private let left = CGRect(x: 0, y: 950, width: 665, height: 32)
private let right = CGRect(x: 850, y: 950, width: 662, height: 32)

@Test func theNotchIsTheGapBetweenTheMenuBarAreas() throws {
    let geometry = try #require(NotchGeometry(screen: screen, left: left, right: right))
    #expect(geometry.notch == CGRect(x: 665, y: 950, width: 185, height: 32))
    #expect(geometry.collapsed(wing: 0) == geometry.notch)
    #expect(geometry.collapsed(wing: NotchGeometry.wing) == CGRect(x: 615, y: 950, width: 285, height: 32))
    // What runs is named beside the notch, no wider than the open card and no taller than the notch.
    #expect(geometry.collapsed(wing: geometry.wideWing) == CGRect(x: 507, y: 950, width: 501, height: 32))
    // Centred on the notch and flush with the top of the screen.
    #expect(geometry.expanded == CGRect(x: 507, y: 442, width: 501, height: 540))
    // Once the card's height is known the panel takes no more room than it, and never more than its own.
    #expect(geometry.expanded(height: nil) == geometry.expanded)
    #expect(geometry.expanded(height: 90) == CGRect(x: 507, y: 892, width: 501, height: 90))
    #expect(geometry.expanded(height: 900) == geometry.expanded)
}

@Test func aScreenWithoutANotchHasNoPanel() {
    #expect(NotchGeometry(screen: screen, left: nil, right: nil) == nil)
    #expect(NotchGeometry(screen: screen, left: left, right: nil) == nil)
    // Areas that meet leave no notch between them.
    #expect(NotchGeometry(screen: screen, left: left, right: left.offsetBy(dx: 665, dy: 0)) == nil)
}

@Test func theOpenPanelStaysOnASecondaryScreenSetToTheRight() throws {
    let offset = screen.offsetBy(dx: 1920, dy: 100)
    let geometry = try #require(
        NotchGeometry(screen: offset, left: left.offsetBy(dx: 1920, dy: 100), right: right.offsetBy(dx: 1920, dy: 100)))
    #expect(geometry.notch.minX == 2585 && geometry.notch.maxY == offset.maxY)
    #expect(offset.contains(geometry.expanded))
}
