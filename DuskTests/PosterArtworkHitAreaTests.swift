#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import Dusk

/// Landscape art fills a 2:3 poster and overflows it on both sides. The clip
/// only hides the overflow: it still took the taps meant for the card before
/// it, so tapping one poster in a row opened its neighbour.
@MainActor
struct PosterArtworkHitAreaTests {
    @Test func landscapeArtworkTakesNoTapsOutsideItsPoster() async throws {
        let imageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("poster-hit-\(UUID().uuidString).png")
        let landscape = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 180)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        }
        try #require(landscape.pngData()).write(to: imageURL)
        defer { try? FileManager.default.removeItem(at: imageURL) }

        // The poster covers x 150...250 of the 400 pt wide probe behind it;
        // its unclipped 16:9 image would cover about 67...333.
        let probe = UIView()
        let host = UIHostingController(rootView: ZStack {
            ProbeView(view: probe)
            PosterActionCard(action: {}, imageURL: imageURL, title: "Card", width: 100)
        }
        .frame(width: 400, height: 300)
        .environment(MediaService()))

        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()

        // The image has loaded once its colour is on screen in the poster.
        let center = window.convert(CGPoint(x: 200, y: 135), from: probe)
        var loaded = false
        for _ in 0..<50 where !loaded {
            try await Task.sleep(for: .milliseconds(100))
            loaded = isRed(at: window.convert(CGPoint(x: 200, y: 120), from: probe), in: window)
        }
        #expect(loaded)

        #expect(window.hitTest(center, with: nil) !== probe)
        for x in [80.0, 140, 260, 320] {
            let point = window.convert(CGPoint(x: x, y: 135), from: probe)
            #expect(window.hitTest(point, with: nil) === probe, "x \(x)")
        }
    }

    private func isRed(at point: CGPoint, in window: UIWindow) -> Bool {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let pixel = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: format).image { _ in
            window.drawHierarchy(
                in: window.bounds.offsetBy(dx: -point.x, dy: -point.y),
                afterScreenUpdates: true
            )
        }
        var rgba = [UInt8](repeating: 0, count: 4)
        guard let cgImage = pixel.cgImage,
              let context = CGContext(
                data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return false }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return rgba[0] > 200 && rgba[1] < 90 && rgba[2] < 90
    }
}

private struct ProbeView: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}
#endif
