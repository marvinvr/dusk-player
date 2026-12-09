import CoreText
import Foundation
import Testing
@testable import Dusk

/// The CJK subtitle fallback (#109, #85) has to find the bundled font, register
/// it, and rewrite VLCKit's CTFontCreateForString import in the app process.
/// Rendering itself is covered by the simulator check in docs/playback.md.
@Suite("VLCKit CJK subtitle fallback")
struct VLCKitFontFallbackTests {
    @Test func installsInTheAppProcess() {
        #expect(VLCKitEngine.isCJKSubtitleFallbackActive)
    }

    @Test func everyRegionFaceResolvesToTheBundledCollection() throws {
        _ = VLCKitEngine.isCJKSubtitleFallbackActive
        let bundled = try #require(Bundle.main.url(forResource: "NotoSansCJK-Regular", withExtension: "ttc"))
        for name in ["NotoSansCJKsc-Regular", "NotoSansCJKtc-Regular", "NotoSansCJKhk-Regular",
                     "NotoSansCJKjp-Regular", "NotoSansCJKkr-Regular"] {
            let font = CTFontCreateWithName(name as CFString, 20, nil)
            #expect(CTFontCopyPostScriptName(font) as String == name)
            let url = CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL
            #expect(url?.resolvingSymlinksInPath() == bundled.resolvingSymlinksInPath())
        }
    }
}
