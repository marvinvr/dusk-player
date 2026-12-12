import Foundation

enum MediaTextFormatter {
    /// A detail page's Media line: "1080 · H264 · AAC · 6ch".
    static func mediaInfoLine(_ media: MediaVersion?) -> String? {
        guard let media else { return nil }
        var parts: [String] = []
        if let res = media.videoResolution?.uppercased() {
            parts.append(res)
        }
        if let codec = media.videoCodec?.uppercased() {
            parts.append(StreamResolver.isAV1Codec(codec) ? "AV1" : codec)
        }
        if let audioCodec = media.audioCodec?.uppercased() {
            parts.append(audioCodec)
        }
        if let channels = media.audioChannels {
            parts.append("\(channels)ch")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func seasonEpisodeLabel(
        season: Int?,
        episode: Int?,
        separator: String = " · "
    ) -> String? {
        switch (season, episode) {
        case let (season?, episode?):
            return "Season \(season)\(separator)Episode \(episode)"
        case let (season?, nil):
            return "Season \(season)"
        case let (nil, episode?):
            return "Episode \(episode)"
        default:
            return nil
        }
    }

    /// "1982 · Director's Cut". Either part may be missing; nil when both are.
    static func joinedWithEdition(_ base: String?, edition: String?) -> String? {
        [base, edition]
            .compactMap { $0?.nilIfEmpty }
            .joined(separator: " · ")
            .nilIfEmpty
    }

    /// "S2 · E8", for tight spots like the tvOS Next Episode tooltip.
    static func compactSeasonEpisodeLabel(season: Int?, episode: Int?) -> String? {
        switch (season, episode) {
        case let (season?, episode?):
            return "S\(season) · E\(episode)"
        case let (season?, nil):
            return "S\(season)"
        case let (nil, episode?):
            return "E\(episode)"
        default:
            return nil
        }
    }

    static func seasonCount(_ count: Int?) -> String? {
        pluralizedCount(count, singular: "Season", plural: "Seasons")
    }

    static func episodeCount(_ count: Int?) -> String? {
        pluralizedCount(count, singular: "Episode", plural: "Episodes")
    }

    static func watchedCount(_ count: Int?) -> String? {
        guard let count, count > 0 else { return nil }
        return "\(count) watched"
    }

    static func shortDuration(milliseconds: Int?) -> String? {
        guard let milliseconds, milliseconds > 0 else { return nil }
        let totalMinutes = milliseconds / 60_000
        return "\(totalMinutes) min"
    }

    /// YouTube-style compact duration for video clip cards: "12 min", "1 h 4 min".
    static func compactDuration(milliseconds: Int?) -> String? {
        guard let milliseconds, milliseconds > 0 else { return nil }
        let totalMinutes = max(1, milliseconds / 60_000)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60

        if hours > 0 {
            return minutes > 0 ? "\(hours) h \(minutes) min" : "\(hours) h"
        }

        return "\(minutes) min"
    }

    static func playbackDuration(milliseconds: Int?) -> String? {
        guard let milliseconds, milliseconds > 0 else { return nil }
        let totalMinutes = milliseconds / 60_000
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60

        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }

        return "\(minutes)m"
    }

    static func localizedAirDate(_ value: String?) -> String? {
        guard let trimmedValue = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmedValue.isEmpty else {
            return nil
        }

        guard let date = plexAirDateFormatter.date(from: trimmedValue) else {
            return trimmedValue
        }

        return localizedAirDateFormatter.string(from: date)
    }

    /// A full localized upload date, prefixed with relative context for videos
    /// released within the last week: "2 days ago · 17 Jul 2026".
    static func localizedVideoDate(
        _ value: String?,
        relativeTo referenceDate: Date = Date()
    ) -> String? {
        guard let trimmedValue = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmedValue.isEmpty else {
            return nil
        }

        guard let date = plexAirDateFormatter.date(from: trimmedValue) else {
            return trimmedValue
        }

        let fullDate = localizedAirDateFormatter.string(from: date)
        let elapsed = referenceDate.timeIntervalSince(date)
        guard elapsed >= 0, elapsed <= 7 * 24 * 60 * 60 else {
            return fullDate
        }

        let relativeFormatter = RelativeDateTimeFormatter()
        relativeFormatter.locale = .autoupdatingCurrent
        relativeFormatter.unitsStyle = .full
        let relativeDate = relativeFormatter.localizedString(
            for: date,
            relativeTo: referenceDate
        )
        return "\(relativeDate) · \(fullDate)"
    }

    static func clipCardSubtitle(
        originallyAvailableAt: String?,
        duration: Int?,
        fallbackYear: Int? = nil
    ) -> String? {
        let date = localizedVideoDate(originallyAvailableAt) ?? fallbackYear.map(String.init)
        return [date, compactDuration(milliseconds: duration)]
            .compactMap { $0 }
            .joined(separator: " · ")
            .nilIfEmpty
    }

    static func progress(durationMs: Int?, offsetMs: Int?) -> Double? {
        guard let durationMs,
              let offsetMs,
              durationMs > 0,
              offsetMs > 0 else {
            return nil
        }

        return Double(offsetMs) / Double(durationMs)
    }

    static func mediaTypeIconName(_ type: MediaKind) -> String {
        switch type {
        case .movie:
            return "film"
        case .show:
            return "tv.fill"
        case .person:
            return "person.fill"
        case .episode:
            return "play.rectangle"
        case .season:
            return "rectangle.stack"
        default:
            return "square.grid.2x2"
        }
    }

    /// Play Version item title: the version's own name when the server gives
    /// it one ("Director's Cut", Jellyfin), else resolution plus dynamic
    /// range, nothing else ("4K · Dolby Vision", "1080p"). SDR goes unsaid.
    static func playbackVersionTitle(_ media: MediaVersion) -> String {
        if let name = media.name?.nilIfEmpty { return name }
        return playbackVersionQuality(media) ?? "Version \(media.id)"
    }

    /// The collapsed version dropdown's label: the resolution alone ("4K",
    /// "1080p"), else the full title. The menu items keep the full title.
    static func playbackVersionResolutionTitle(_ media: MediaVersion) -> String {
        playbackVersionResolution(media) ?? playbackVersionTitle(media)
    }

    /// Resolution plus dynamic range ("4K · Dolby Vision"), nil when unknown.
    private static func playbackVersionQuality(_ media: MediaVersion) -> String? {
        var parts = [playbackVersionResolution(media)].compactMap { $0 }
        if let video = media.parts.flatMap(\.streams).first(where: { $0.kind == .video }) {
            if video.dolbyVision?.present == true || video.dolbyVision?.profile != nil {
                parts.append("Dolby Vision")
            } else if StreamResolver.hdrTransfer(of: video) != nil {
                parts.append(StreamResolver.hdrVideoLabel(for: media))
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Play Version item secondary text: size first, then codecs, container,
    /// bitrate, Optimized and the owning library when copies span libraries.
    /// A named version leads with the resolution and dynamic range its title
    /// would otherwise show.
    static func playbackVersionDetail(_ media: MediaVersion, library: String? = nil) -> String? {
        var parts: [String] = []
        if media.name?.nilIfEmpty != nil, let quality = playbackVersionQuality(media) {
            parts.append(quality)
        }
        let sizes = media.parts.compactMap(\.size)
        if sizes.count == media.parts.count, !sizes.isEmpty, sizes.allSatisfy({ $0 > 0 }) {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(sizes.reduce(0, +)), countStyle: .file))
        }
        for value in [media.videoCodec, media.audioCodec, media.container] {
            if let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                parts.append(value.uppercased())
            }
        }
        if let bitrate = playbackVersionBitrate(media) { parts.append(bitrate) }
        if media.optimizedForStreaming == 1 { parts.append("Optimized") }
        if let library = library?.nilIfEmpty { parts.append(library) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func pluralizedCount(
        _ count: Int?,
        singular: String,
        plural: String
    ) -> String? {
        guard let count, count > 0 else { return nil }
        let label = count == 1 ? singular : plural
        return "\(count) \(label)"
    }

    private static func playbackVersionResolution(_ media: MediaVersion) -> String? {
        if let resolution = media.videoResolution?.trimmingCharacters(in: .whitespacesAndNewlines),
           !resolution.isEmpty {
            let normalized = resolution.lowercased()
            switch normalized {
            case "4k":
                return "4K"
            case "sd":
                return "SD"
            default:
                if normalized.hasSuffix("p") {
                    return normalized.dropLast().allSatisfy(\.isNumber)
                        ? "\(normalized.dropLast())p"
                        : resolution
                }
                return normalized.allSatisfy(\.isNumber) ? "\(normalized)p" : resolution.uppercased()
            }
        }

        guard let height = media.height, height > 0 else { return nil }
        switch height {
        case 2000...:
            return "4K"
        default:
            return "\(height)p"
        }
    }

    private static func playbackVersionBitrate(_ media: MediaVersion) -> String? {
        guard let bitrate = media.bitrate, bitrate > 0 else { return nil }
        if bitrate >= 1000 {
            let megabits = Double(bitrate) / 1000.0
            return String(format: megabits >= 10 ? "%.0f Mbps" : "%.1f Mbps", megabits)
        }
        return "\(bitrate) kbps"
    }

    private static let plexAirDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let localizedAirDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.setLocalizedDateFormatFromTemplate("d MMM y")
        return formatter
    }()

}
