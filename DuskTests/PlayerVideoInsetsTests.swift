import SwiftUI
import Testing
@testable import Dusk

/// iPhone 17 Pro Max landscape / portrait safe areas.
struct PlayerVideoInsetsTests {
    private let landscape = EdgeInsets(top: 0, leading: 62, bottom: 20, trailing: 62)
    private let portrait = EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0)

    @Test func fitKeepsClearOfTheDynamicIslandSides() {
        let insets = PlayerOverlayLayout.videoInsets(safeArea: landscape, fillsScreen: false, isPad: false)
        #expect(insets == EdgeInsets(top: 0, leading: 62, bottom: 0, trailing: 62))
    }

    @Test func fitIsSymmetricWhenOnlyOneSideIsInset() {
        let insets = PlayerOverlayLayout.videoInsets(
            safeArea: EdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 47),
            fillsScreen: false,
            isPad: false
        )
        #expect(insets.leading == 47)
        #expect(insets.trailing == 47)
    }

    @Test func fitInPortraitClearsTheIslandTopAndBottom() {
        let insets = PlayerOverlayLayout.videoInsets(safeArea: portrait, fillsScreen: false, isPad: false)
        #expect(insets == EdgeInsets(top: 62, leading: 0, bottom: 62, trailing: 0))
    }

    @Test func zoomFillsTheWholeScreen() {
        let insets = PlayerOverlayLayout.videoInsets(safeArea: landscape, fillsScreen: true, isPad: false)
        #expect(insets == EdgeInsets())
    }

    @Test func iPadIgnoresTheStatusBarInset() {
        let insets = PlayerOverlayLayout.videoInsets(
            safeArea: EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0),
            fillsScreen: false,
            isPad: true
        )
        #expect(insets == EdgeInsets())
    }

    #if os(iOS)
    @Test func raisedOverlaysSitAboveTheReportedControls() {
        let inset = PlayerOverlayLayout.raisedBottomInset(controlsTopY: 932, screenBottomY: 1032)
        #expect(inset == 108)
        let portrait = PlayerOverlayLayout.raisedBottomInset(controlsTopY: 760, screenBottomY: 874)
        #expect(portrait == 122)
    }

    @Test func raisedOverlaysFallBackUntilTheControlsReport() {
        let inset = PlayerOverlayLayout.raisedBottomInset(controlsTopY: nil, screenBottomY: 1032)
        #expect(inset == PlayerOverlayLayout.skipMarkerRaisedBottomInset)
    }
    #endif
}
