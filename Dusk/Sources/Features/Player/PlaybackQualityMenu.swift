import Foundation

/// The player's Quality choices for one media version. The basic list is the
/// original plus one preset per lower resolution, titled by resolution only;
/// Advanced is every preset with its bitrate, unfiltered.
struct PlaybackQualityMenu {
    struct Option: Identifiable {
        let preset: PlaybackQualityPreset
        let title: String
        let subtitle: String?

        var id: PlaybackQualityPreset.ID { preset.id }
    }

    let selected: PlaybackQualityPreset
    let options: [Option]
    /// The basic row to mark: the selected preset's own, or for an Advanced
    /// choice the transcode row of the same resolution. Nil when it has none.
    let selectedOptionID: Option.ID?

    init(media: MediaVersion, selected: PlaybackQualityPreset) {
        self.selected = selected
        let sourceTitle = media.resolutionHeight.map { $0 == 2160 ? "4K" : "\($0)p" }
        options = PlaybackQualityPreset.basicPresets(for: media).map { preset in
            guard let height = preset.videoHeight else {
                return Option(
                    preset: preset,
                    title: sourceTitle ?? preset.displayName,
                    subtitle: sourceTitle == nil ? nil : preset.displayName
                )
            }
            return Option(preset: preset, title: "\(height)p", subtitle: nil)
        }
        selectedOptionID = options.first { $0.preset.videoHeight == selected.videoHeight }?.id
    }

    /// The selection has no basic row, so only Advanced can show it.
    var opensAdvanced: Bool { selectedOptionID == nil }

    /// Names the current quality: by resolution, or in full for an Advanced one.
    var currentTitle: String {
        options.first { $0.preset == selected }?.title ?? selected.displayName
    }
}

extension PlaybackQualityPreset {
    /// The bitrate the basic list aims for at each resolution.
    private static let basicTargets: [PlaybackQualityPreset] = [
        .p1080_8Mbps, .p720_3Mbps, .p480_1_5Mbps, .p320_720Kbps, .p240_320Kbps,
    ]

    /// Original, then one preset per resolution below the source. A target the
    /// source's bitrate does not exceed gives way to the highest smaller preset
    /// of that resolution, or the resolution is left out.
    static func basicPresets(for media: MediaVersion) -> [PlaybackQualityPreset] {
        let sourceHeight = media.resolutionHeight ?? .max
        return [.original] + basicTargets.compactMap { target in
            guard let height = target.videoHeight, height < sourceHeight,
                  let targetBitrate = target.videoBitrateKbps else { return nil }
            return displayOrder.first { preset in
                guard preset.videoHeight == height, let bitrate = preset.videoBitrateKbps else { return false }
                return bitrate <= targetBitrate && bitrate < media.sourceBitrateKbps ?? .max
            }
        }
    }

    /// The preset for converting undecodable audio: the source's resolution or
    /// the next one down, at the highest bitrate below the source's. A source
    /// below every bitrate takes the lowest one there, which only caps it.
    static func audioFallback(for media: MediaVersion) -> PlaybackQualityPreset {
        let sourceHeight = media.resolutionHeight
        var candidates = displayOrder.filter { !$0.isOriginal }
        if let sourceHeight {
            let height = candidates.compactMap(\.videoHeight).first { $0 <= sourceHeight }
            candidates.removeAll { $0.videoHeight != height }
        }
        return candidates.first { ($0.videoBitrateKbps ?? 0) < media.sourceBitrateKbps ?? .max }
            ?? candidates.last ?? .p240_320Kbps
    }
}

extension MediaVersion {
    /// The resolution class ("1080" for 1920×800 and 1440×1080 alike): the
    /// frame's 16:9 height, from whichever side fills it, snapped to a
    /// standard one. The server's label only counts without a frame size.
    var resolutionHeight: Int? {
        let video = parts.lazy.flatMap(\.streams).first { $0.kind == .video }
        let sides = [width ?? video?.width, height ?? video?.height].compactMap { $0 }.filter { $0 > 0 }
        guard sides.count == 2, let long = sides.max(), let short = sides.min() else {
            return Self.height(fromVideoResolution: videoResolution)
                ?? [height, video?.height].compactMap { $0 }.first { $0 > 0 }
        }
        let frameHeight = max(short, long * 9 / 16)
        return [2160, 1440, 1080, 720, 576, 480, 360, 320, 240].first { frameHeight * 10 >= $0 * 9 } ?? frameHeight
    }

    var sourceBitrateKbps: Int? {
        [bitrate, parts.lazy.flatMap(\.streams).first { $0.kind == .video }?.bitrate]
            .compactMap { $0 }.first { $0 > 0 }
    }

    private static func height(fromVideoResolution videoResolution: String?) -> Int? {
        guard let videoResolution else { return nil }

        let normalized = videoResolution.lowercased()
        if normalized.contains("4k") || normalized.contains("uhd") {
            return 2160
        }

        if normalized.contains("1080") { return 1080 }
        if normalized.contains("720") { return 720 }
        if normalized.contains("576") { return 576 }
        if normalized.contains("480") || normalized.contains("sd") { return 480 }
        if normalized.contains("320") { return 320 }
        if normalized.contains("240") { return 240 }

        return nil
    }
}
