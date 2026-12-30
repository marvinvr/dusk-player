import Foundation

/// The quality last chosen by hand, a limit for playbacks started within a
/// day of the choice.
struct RememberedPlaybackQuality: Codable, Equatable {
    static let lifetime: TimeInterval = 24 * 60 * 60
    /// Converting costs picture and server load, so it has to save a good
    /// part of the bitrate: 720p at 4 Mbps stays as it is with 3 chosen.
    static let worthwhileBitrateFactor = 1.5

    let preset: PlaybackQualityPreset
    let chosenAt: Date

    /// The preset a new playback of `media` starts in; nil plays the original.
    func startingPreset(for media: MediaVersion, now: Date) -> PlaybackQualityPreset? {
        let age = now.timeIntervalSince(chosenAt)
        guard age >= 0, age < Self.lifetime,
              let limit = preset.videoBitrateKbps, let height = preset.videoHeight else { return nil }
        if let bitrate = media.sourceBitrateKbps {
            return Double(bitrate) > Double(limit) * Self.worthwhileBitrateFactor ? preset : nil
        }
        return (media.resolutionHeight ?? 0) > height ? preset : nil
    }
}

struct RememberedPlaybackQualityStore {
    static let key = "rememberedPlaybackQuality"

    var defaults: UserDefaults = .standard

    var quality: RememberedPlaybackQuality? {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(RememberedPlaybackQuality.self, from: $0) }
    }

    /// Original is the default, so choosing it forgets the last choice.
    func remember(_ preset: PlaybackQualityPreset, now: Date = .now) {
        guard !preset.isOriginal,
              let data = try? JSONEncoder().encode(RememberedPlaybackQuality(preset: preset, chosenAt: now)) else {
            defaults.removeObject(forKey: Self.key)
            return
        }
        defaults.set(data, forKey: Self.key)
    }
}
