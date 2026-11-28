import Foundation
import Testing
@testable import HDiffMac

@Test func shelfDragDistinguishesReorderRemovalAndCancelledDrops() {
    let start = CGPoint(x: 115, y: 26)
    let viewport = CGSize(width: 780, height: 52)
    func placement(_ x: Double, _ y: Double, firstCenter: CGFloat = 115) -> ShelfDropPlacement {
        ShelfDropPlacement.resolve(start: start, end: CGPoint(x: x, y: y), viewport: viewport,
                                   count: 4, firstCenter: firstCenter, stride: 210)
    }

    #expect(placement(333, 30) == .reorder(1))
    #expect(placement(333, 30, firstCenter: -95) == .reorder(2))
    #expect(placement(130, -16) == .remove)
    #expect(placement(140, 79) == .remove)
    #expect(placement(345, 78) == .cancel)
    #expect(placement(118, 57) == .cancel)
    #expect(placement(812, 26) == .cancel)
}
