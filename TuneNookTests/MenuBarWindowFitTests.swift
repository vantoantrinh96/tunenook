import AppKit
import Testing
@testable import TuneNook

@Suite struct MenuBarWindowFitTests {
    /// macOS 27.2.1: window 429pt tall for 386pt of content, hanging from the menu bar at y = 1050.
    @Test func shrinksToContentKeepingTheTopEdge() {
        let frame = NSRect(x: 1432, y: 1050 - 429, width: 300, height: 429)
        let fitted = MenuBarWindowFit.frame(for: frame, contentHeight: 429, fittingHeight: 386)
        #expect(fitted == NSRect(x: 1432, y: 1050 - 386, width: 300, height: 386))
    }

    @Test func growsWhenContentGetsTaller() {
        let frame = NSRect(x: 0, y: 600, width: 300, height: 386)
        let fitted = MenuBarWindowFit.frame(for: frame, contentHeight: 386, fittingHeight: 420)
        #expect(fitted == NSRect(x: 0, y: 566, width: 300, height: 420))
    }

    @Test func keepsTitleOrBorderAllowance() {
        // Frame 4pt taller than its content area: the allowance stays.
        let frame = NSRect(x: 0, y: 0, width: 300, height: 433)
        let fitted = MenuBarWindowFit.frame(for: frame, contentHeight: 429, fittingHeight: 386)
        #expect(fitted?.height == 390)
    }

    @Test func leavesAFittingWindowAlone() {
        let frame = NSRect(x: 0, y: 0, width: 300, height: 386)
        #expect(MenuBarWindowFit.frame(for: frame, contentHeight: 386, fittingHeight: 386.3) == nil)
        #expect(MenuBarWindowFit.frame(for: frame, contentHeight: 386, fittingHeight: 0) == nil)
    }
}
