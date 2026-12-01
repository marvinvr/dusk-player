#if os(macOS)
import AppKit
import SwiftUI

/// The Mac's alternate app icons: the picked `DuskAppIcon` drawn as the Dock
/// icon (`NSApplication.applicationIconImage`) while Dusk runs. There is no
/// macOS alternate-icon API, so Finder, Launchpad and the Dock after quitting
/// keep the bundle icon. The artwork is the same flattened preview the iOS
/// picker shows (generated with the icons), cut to the macOS icon shape.
@MainActor
enum MacDockIcon {
    /// What the Dock shows now; nil until the first `show`.
    private static var shown: DuskAppIcon?

    /// Shows `icon` in the Dock. The default icon hands the Dock back the
    /// bundle's own icon rather than a redrawing of it.
    static func show(_ icon: DuskAppIcon) {
        guard icon != shown else { return }
        shown = icon
        guard icon != .dusk, let artwork = NSImage(named: icon.previewImageName) else {
            NSApp.applicationIconImage = nil
            return
        }
        NSApp.applicationIconImage = dockImage(artwork: artwork)
    }

    /// The macOS icon grid on a 1024 canvas, measured from the compiled
    /// bundle icon (`DuskIcon.icns`): an 824 body centred with a 100 margin,
    /// continuous corners of 185.4, and a soft shadow that sits a little low.
    enum Grid {
        static let canvas: CGFloat = 1024
        static let body: CGFloat = 824
        static let cornerRadius: CGFloat = 185.4
        static let shadowBlur: CGFloat = 30
        static let shadowOffset: CGFloat = 8
        static let shadowOpacity: CGFloat = 0.2
    }

    /// Full-bleed square artwork in the macOS icon shape, drawn on demand so
    /// it stays sharp at every Dock size.
    nonisolated static func dockImage(artwork: NSImage, size: CGFloat = 512) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let scale = rect.width / Grid.canvas
            let side = Grid.body * scale
            let body = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
            let shape = RoundedRectangle(cornerRadius: Grid.cornerRadius * scale, style: .continuous)
                .path(in: body)
                .cgPath

            // Shadow first, from the filled shape, then the artwork clipped
            // to it on top. Core Graphics takes shadow offset and blur in
            // device space, which can be flipped and scaled against this
            // drawing's space (the Dock's and a bitmap's differ), so map them.
            let toDevice = context.userSpaceToDeviceSpaceTransform
            let offset = CGSize(width: 0, height: -Grid.shadowOffset * scale).applying(toDevice)
            let deviceScale = hypot(toDevice.a, toDevice.b)
            context.saveGState()
            context.setShadow(
                offset: offset,
                blur: Grid.shadowBlur * scale * deviceScale,
                color: NSColor.black.withAlphaComponent(Grid.shadowOpacity).cgColor
            )
            context.addPath(shape)
            context.setFillColor(NSColor.black.cgColor)
            context.fillPath()
            context.restoreGState()

            context.saveGState()
            context.addPath(shape)
            context.clip()
            artwork.draw(in: body, from: .zero, operation: .sourceOver, fraction: 1)
            context.restoreGState()
            return true
        }
        return image
    }
}
#endif
