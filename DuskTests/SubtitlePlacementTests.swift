import CoreGraphics
import CoreMedia
import Foundation
import Testing
@testable import Dusk

struct SubtitlePlacementTests {
    private let hd = CGSize(width: 1920, height: 1080)
    /// Sintel: 2.35:1 scope.
    private let scope = CGSize(width: 1920, height: 818)

    /// An Apple TV at 1080p: 60 pt overscan safe area at the bottom.
    private func tv(covered: CGFloat = 0) -> SubtitlePlacement {
        SubtitlePlacement(
            containerSize: CGSize(width: 1920, height: 1080),
            bottomSafeInset: 60,
            coveredHeight: covered,
            spacing: 28,
            displayScale: 1
        )
    }

    private func close(_ value: Double, _ expected: Double) -> Bool {
        abs(value - expected) < 0.001
    }

    // MARK: - Resting place

    @Test func fullHeightPictureRestsOnTheSafeArea() {
        #expect(tv().restingCueBottom(videoSize: hd, fillsContainer: false) == 60)
    }

    @Test func letterboxedFilmRestsInTheBarNotOnThePicture() {
        // Bars of 131 pt: the cue sits in the bar, at the safe area.
        let placement = tv()
        #expect(close(placement.pictureBottomInset(videoSize: scope, fillsContainer: false), 131))
        #expect(placement.restingCueBottom(videoSize: scope, fillsContainer: false) == 60)
    }

    @Test func viewWithoutSafeAreaRestsAtFivePercent() {
        let placement = SubtitlePlacement(containerSize: CGSize(width: 1600, height: 900))
        #expect(close(placement.restingCueBottom(videoSize: hd, fillsContainer: false), 45))
    }

    @Test func veryTallBarsKeepTheCueNearThePicture() {
        // iPhone portrait: a 16:9 picture 221 pt tall with bars of ~316 pt.
        let placement = SubtitlePlacement(containerSize: CGSize(width: 393, height: 852), bottomSafeInset: 34)
        let picture = placement.pictureHeight(videoSize: hd, fillsContainer: false)
        let bar = placement.pictureBottomInset(videoSize: hd, fillsContainer: false)
        let resting = placement.restingCueBottom(videoSize: hd, fillsContainer: false)
        #expect(close(resting, bar - picture * SubtitlePlacement.maximumDropBelowPicture))
        #expect(resting < bar)
    }

    @Test func zoomedPictureRestsOnTheView() {
        // Aspect fill runs a 4:3 picture past an iPhone's view: anchor to the view.
        let fourByThree = CGSize(width: 1440, height: 1080)
        let placement = SubtitlePlacement(containerSize: CGSize(width: 874, height: 402), bottomSafeInset: 21)
        #expect(placement.pictureBottomInset(videoSize: fourByThree, fillsContainer: true) < 0)
        #expect(placement.restingCueBottom(videoSize: fourByThree, fillsContainer: true) == 21)
    }

    // MARK: - Above the controls

    @Test func cueRisesAboveTheControls() {
        #expect(tv(covered: 200).cueBottom(videoSize: hd, fillsContainer: false) == 228)
    }

    @Test func lowControlsLeaveTheCueAtRest() {
        #expect(tv(covered: 20).cueBottom(videoSize: hd, fillsContainer: false) == 60)
    }

    @Test func riseIsCappedInAVeryShortWindow() {
        let placement = SubtitlePlacement(
            containerSize: CGSize(width: 400, height: 100),
            coveredHeight: 200,
            spacing: 10
        )
        #expect(close(placement.cueBottom(videoSize: .zero, fillsContainer: false), 75))
    }

    // MARK: - libvlc

    @Test func vlcFullHeightCueIsNotRaisedAtRest() {
        // libvlc rests at 4% (43 pt), already below the 60 pt safe area.
        #expect(tv().vlcMargin(videoSize: hd, lowersAtRest: true) == 0)
    }

    @Test func vlcLetterboxedCueComesDownToThePictureEdge() {
        // The bar is out of libvlc's reach: down by its whole 4% margin.
        let margin = tv().vlcMargin(videoSize: scope, lowersAtRest: true)
        #expect(close(margin, -SubtitlePlacement.vlcRestingCueBottom))
    }

    @Test func vlcImageSubtitlesStayAtRestButClearTheControls() {
        #expect(tv().vlcMargin(videoSize: scope, lowersAtRest: false) == 0)
        // Controls 300 pt up: the cue's bottom goes to 328 from 131 + 4% of 818.
        let margin = tv(covered: 300).vlcMargin(videoSize: scope, lowersAtRest: false)
        #expect(close(margin, (328 - (131 + 0.04 * 818)) / 818))
    }

    @Test func vlcCueRisesAboveTheControls() {
        let placement = SubtitlePlacement(
            containerSize: CGSize(width: 1600, height: 900),
            coveredHeight: 170,
            spacing: 10
        )
        #expect(close(placement.vlcMargin(videoSize: hd, lowersAtRest: true), (180 - 36) / 900))
    }

    @Test func vlcWithoutAContainerDoesNotMove() {
        let placement = SubtitlePlacement(containerSize: .zero, coveredHeight: 100)
        #expect(placement.vlcMargin(videoSize: hd, lowersAtRest: true) == 0)
    }
}

struct SubtitleCueTextTests {
    @Test func keepsItalicAndTrimsTheCue() throws {
        let italic = NSAttributedString(
            string: "  It has shed",
            attributes: [NSAttributedString.Key(kCMTextMarkupAttribute_ItalicStyle as String): true]
        )
        let plain = NSAttributedString(string: " much innocent blood.\n")
        let combined = NSMutableAttributedString(attributedString: italic)
        combined.append(plain)
        let text = try #require(SubtitleCueText.make(from: [combined]))
        #expect(String(text.characters) == "It has shed much innocent blood.")
        #expect(text.runs.first?.inlinePresentationIntent == .emphasized)
        #expect(text.runs.last?.inlinePresentationIntent == nil)
    }

    @Test func joinsLinesAndDropsBlankCues() {
        let lines = [NSAttributedString(string: "One"), NSAttributedString(string: "Two")]
        #expect(SubtitleCueText.make(from: lines).map { String($0.characters) } == "One\nTwo")
        #expect(SubtitleCueText.make(from: [NSAttributedString(string: " \n")]) == nil)
    }
}
