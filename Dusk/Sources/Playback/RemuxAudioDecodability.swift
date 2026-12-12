import Foundation

/// The remux's audio, as the server actually wrote it, is something
/// AVFoundation cannot decode. The session plays the picture in silence and
/// stutters, with no item error (Tenet on Jellyfin), so the loader refuses
/// the init segment instead and the coordinator asks for ALAC (up to 5.1)
/// or E-AC-3.
struct UnplayableRemuxAudio: Error, Equatable, Sendable, CustomStringConvertible {
    let description: String
}

/// Reads the FLAC `STREAMINFO` of an fMP4 init segment (`fLaC` sample entry
/// with a `dfLa` box) and refuses sample sizes AVFoundation cannot decode.
///
/// Measured 2026-12-01 on the tvOS 27.2 and iOS simulators: 16/24-bit FLAC
/// decodes bit-exact; 32-bit FLAC fails in `AVAssetReader` with -11855
/// ("Cannot Decode", `'!dat'`), and `AVPlayer` shows the picture with no sound
/// while the clock loses ~1 s every 30 s (the device's periodic chop).
/// jellyfin-ffmpeg 12.4 writes 32-bit FLAC from some DTS-HD MA tracks
/// (Tenet's 5.1, `s32p` with 24 significant bits) and 24-bit from others
/// (the Gravity DTS:X 7.1 demo), so only the init segment tells.
enum FLACStreamInfo {
    /// The deepest sample size AVFoundation's FLAC decoder accepts.
    static let maximumDecodableBitsPerSample = 24

    /// What the first `dfLa` box's `STREAMINFO` declares.
    struct Header: Equatable, Sendable {
        var sampleRate: Int
        var channels: Int
        var bitsPerSample: Int
    }

    /// Bits per sample from the first `dfLa` box's `STREAMINFO`, or nil when
    /// the segment carries no FLAC track (or the box is malformed).
    static func bitsPerSample(inInitSegment data: Data) -> Int? {
        header(inInitSegment: data)?.bitsPerSample
    }

    /// The first `dfLa` box's `STREAMINFO`, or nil when the segment carries
    /// no FLAC track (or the box is malformed). Playback Info falls back to
    /// it when AVPlayer's own track read comes back empty.
    static func header(inInitSegment data: Data) -> Header? {
        let bytes = [UInt8](data)
        let tag = Array("dfLa".utf8)
        var index = 4
        while index + 4 <= bytes.count {
            defer { index += 1 }
            guard bytes[index] == tag[0], bytes[index + 1] == tag[1],
                  bytes[index + 2] == tag[2], bytes[index + 3] == tag[3] else { continue }
            let boxStart = index - 4
            let boxSize = Int(MP4BoxRewriter.readUInt32(bytes, at: boxStart))
            // size + type + version/flags, then the metadata blocks.
            let boxEnd = boxStart + boxSize
            guard boxSize >= 12, boxEnd <= bytes.count else { continue }
            var block = index + 8
            while block + 4 <= boxEnd {
                let header = bytes[block]
                let length = Int(bytes[block + 1]) << 16 | Int(bytes[block + 2]) << 8 | Int(bytes[block + 3])
                let body = block + 4
                guard body + length <= boxEnd else { return nil }
                if header & 0x7F == 0 {
                    // STREAMINFO: 2+2 block sizes, 3+3 frame sizes, then
                    // 20 bits sample rate, 3 bits channels-1, 5 bits bps-1.
                    guard length >= 34 else { return nil }
                    let sampleRate = Int(bytes[body + 10]) << 12 | Int(bytes[body + 11]) << 4
                        | Int(bytes[body + 12] >> 4)
                    let packed = bytes[body + 12]
                    let channels = Int((packed >> 1) & 0x07) + 1
                    let bitsMinusOne = Int(packed & 0x01) << 4 | Int(bytes[body + 13] >> 4)
                    return Header(sampleRate: sampleRate, channels: channels, bitsPerSample: bitsMinusOne + 1)
                }
                if header & 0x80 != 0 { break }
                block = body + length
            }
            return nil
        }
        return nil
    }

    /// Why AVFoundation cannot play the FLAC in this init segment; nil when
    /// it has none or AVFoundation decodes it.
    static func unplayableAudio(inInitSegment data: Data) -> UnplayableRemuxAudio? {
        guard let bits = bitsPerSample(inInitSegment: data), bits > maximumDecodableBitsPerSample else {
            return nil
        }
        return UnplayableRemuxAudio(
            description: "the server wrote \(bits)-bit FLAC, which AVFoundation cannot decode (16/24-bit only)"
        )
    }
}
