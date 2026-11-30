import Foundation

/// Keeps a server's HLS master to the one stream Dusk asked for
/// (`PlaybackTraits.remuxNeedsVariantFilter`, docs/jellyfin/04-architecture.md
/// §12.3).
///
/// Jellyfin's master for an HDR source always adds a tone-mapped H.264 SDR
/// variant at the same bandwidth (Dolby Vision 5 a third, plain HEVC, one),
/// and AVPlayer picks variants by display: on an SDR panel it would take the
/// tone-mapped one and start a 4K re-encode nobody asked for (03 §5.2). The
/// first variant is always the one the request's profile describes. The
/// master also lists every text subtitle as a rendition, the requested one
/// `DEFAULT=YES`; Plex's lists only the requested one, which is what the
/// player expects.
enum HLSVariantFilter {
    /// The master with only its first `EXT-X-STREAM-INF` variant, no I-frame
    /// or image (trickplay) variants, and only the `DEFAULT=YES` subtitle
    /// rendition (none when subtitles are off; the variant's `SUBTITLES`
    /// group goes with them). With `keepsDolbyVision` false a `dvh1`/`dvhe`
    /// entry leaves `SUPPLEMENTAL-CODECS`: the server advertises it even
    /// when it stripped Dolby Vision from the stream (03 §5.3). HDR10+'s
    /// `…/cdm4` stays. A media playlist comes back unchanged.
    static func firstVariantOnly(_ playlist: String, keepsDolbyVision: Bool) -> String {
        guard playlist.contains("#EXT-X-STREAM-INF") else { return playlist }
        let lines = playlist.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        var keptSubtitleGroups = Set<String>()
        for line in lines where isSubtitleRendition(line) {
            if let attributes = HLSAttributeList(line: line), attributes.value(of: "DEFAULT") == "YES",
               let group = attributes.quotedValue(of: "GROUP-ID") {
                keptSubtitleGroups.insert(group)
            }
        }

        var output: [String] = []
        var hasVariant = false
        var dropsNextURI = false
        for line in lines {
            if line.hasPrefix("#EXT-X-STREAM-INF") {
                if hasVariant {
                    dropsNextURI = true
                } else {
                    hasVariant = true
                    output.append(pinnedVariantLine(line, keepsDolbyVision: keepsDolbyVision, subtitleGroups: keptSubtitleGroups))
                }
            } else if line.hasPrefix("#EXT-X-I-FRAME-STREAM-INF") || line.hasPrefix("#EXT-X-IMAGE-STREAM-INF") {
                continue
            } else if isSubtitleRendition(line) {
                if HLSAttributeList(line: line)?.value(of: "DEFAULT") == "YES" { output.append(line) }
            } else if !line.isEmpty, !line.hasPrefix("#") {
                if dropsNextURI {
                    dropsNextURI = false
                } else {
                    output.append(line)
                }
            } else {
                output.append(line)
            }
        }
        return output.joined(separator: "\n")
    }

    private static func isSubtitleRendition(_ line: String) -> Bool {
        line.hasPrefix("#EXT-X-MEDIA:") && HLSAttributeList(line: line)?.value(of: "TYPE") == "SUBTITLES"
    }

    private static func pinnedVariantLine(_ line: String, keepsDolbyVision: Bool, subtitleGroups: Set<String>) -> String {
        guard var attributes = HLSAttributeList(line: line) else { return line }
        if let group = attributes.quotedValue(of: "SUBTITLES"), !subtitleGroups.contains(group) {
            attributes.remove("SUBTITLES")
        }
        if !keepsDolbyVision, let supplemental = attributes.quotedValue(of: "SUPPLEMENTAL-CODECS") {
            let kept = supplemental.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { entry in
                    let lowered = entry.lowercased()
                    return !entry.isEmpty && !lowered.hasPrefix("dvh1") && !lowered.hasPrefix("dvhe")
                }
            if kept.isEmpty {
                attributes.remove("SUPPLEMENTAL-CODECS")
            } else {
                attributes.setQuoted("SUPPLEMENTAL-CODECS", to: kept.joined(separator: ","))
            }
        }
        return attributes.line
    }
}


/// Starts a server HLS stream at a resume point with one transcode job, for
/// servers whose transcoder follows the segment requests
/// (`PlaybackTraits.remuxTranscodeFollowsSegmentRequests`, Jellyfin).
///
/// Jellyfin starts ffmpeg at the first segment asked for and restarts it for
/// an earlier or a far one; the init segment always starts it at 0. A resumed
/// start that loads the init, then segment 0, then seeks to the resume point
/// costs a job per step. Measured on jellyfin-demo 12.4 (Knives Out at 600 s):
/// - `#EXT-X-START:TIME-OFFSET=t,PRECISE=NO` in the media playlist makes the
///   segment containing t AVPlayer's first (`PRECISE=YES` starts three
///   segments earlier, so the primed job would restart);
/// - a one-byte request for that segment before the init starts the job
///   there, and the init it writes is then served from disk: one job.
/// The engine still seeks to the exact position once the item is ready.
enum HLSStartOffset {
    /// `playlist` with an `EXT-X-START` at `seconds` when it is a media
    /// playlist (`EXTINF`) without one and the start is past 0; unchanged
    /// otherwise.
    static func playlist(_ playlist: String, startingAt seconds: TimeInterval?) -> String {
        guard let seconds, seconds > 0, seconds.isFinite,
              playlist.hasPrefix("#EXTM3U"),
              playlist.contains("#EXTINF"),
              !playlist.contains("#EXT-X-START") else {
            return playlist
        }
        let tag = "#EXT-X-START:TIME-OFFSET=\(String(format: "%.3f", seconds)),PRECISE=NO"
        guard let firstLineEnd = playlist.firstIndex(where: { $0 == "\n" || $0 == "\r\n" }) else {
            return playlist + "\n" + tag
        }
        var result = playlist
        result.insert(contentsOf: "\n" + tag, at: firstLineEnd)
        return result
    }

    /// The segment containing `seconds` in a media playlist, as an absolute
    /// URL; nil at the first segment (the init starts the job there anyway),
    /// past the end, or without segments.
    static func segmentURL(in playlist: String, containing seconds: TimeInterval?, baseURL: URL) -> URL? {
        guard let seconds, seconds > 0, seconds.isFinite else { return nil }
        var elapsed: TimeInterval = 0
        var index = 0
        var pendingDuration: TimeInterval?
        for rawLine in playlist.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("#EXTINF:") {
                let value = line.dropFirst("#EXTINF:".count).prefix { $0 != "," }
                pendingDuration = TimeInterval(value.trimmingCharacters(in: .whitespaces))
            } else if !line.isEmpty, !line.hasPrefix("#"), let duration = pendingDuration {
                pendingDuration = nil
                defer {
                    elapsed += duration
                    index += 1
                }
                guard seconds < elapsed + duration else { continue }
                guard index > 0 else { return nil }
                return URL(string: line, relativeTo: baseURL)?.absoluteURL
            }
        }
        return nil
    }

    /// A rendition playlist of WebVTT segments (`.vtt`/`.webvtt`).
    static func isSubtitlePlaylist(_ playlist: String) -> Bool {
        guard let segment = playlist.components(separatedBy: "\n")
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty && !$0.hasPrefix("#") }),
            let url = URL(string: segment) else { return false }
        return ["vtt", "webvtt"].contains(url.pathExtension.lowercased())
    }

    /// `request` (the init segment's, so it carries the same headers and
    /// User-Agent) aimed at `segment` for its first byte.
    static func primingRequest(for segment: URL, like request: URLRequest) -> URLRequest {
        var priming = request
        priming.url = segment
        priming.httpMethod = "GET"
        priming.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        return priming
    }
}
