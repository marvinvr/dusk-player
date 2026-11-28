import Foundation

/// Joins an HLS fragmented-MP4 init segment and its media segments into one
/// MP4 file (docs/jellyfin/04-architecture.md §15.2).
///
/// Byte-wise concatenation is almost enough: every segment is a `styp` +
/// `moof` + `mdat` run whose `tfdt` carries absolute decode times. The one
/// thing to fix is the `mfhd` sequence number. The server restarts its encoder
/// whenever a segment is asked for after an idle gap (an app suspension, a
/// resumed download, a new server session), and each restart numbers its
/// fragments from 1 again. AVFoundation stops reading at the first number that
/// does not increase (measured on jellyfin-demo: a 120 s file reported 60 s,
/// the restart point), so every `mfhd` is renumbered in file order.
enum FragmentedMP4Joiner {
    enum JoinError: Error, Equatable {
        /// The init segment is not an MP4 with a `moov`.
        case invalidInitSegment
        /// The media segment at this index is not a run of MP4 boxes with at
        /// least one `moof`.
        case invalidSegment(index: Int)
    }

    /// Writes `initSegment` followed by every segment to `output`, replacing
    /// it. Each segment is read, renumbered and appended in turn.
    static func join(initSegment: URL, segments: [URL], to output: URL) throws {
        let header = try Data(contentsOf: initSegment)
        guard containsTopLevelBox("moov", in: [UInt8](header)) else { throw JoinError.invalidInitSegment }

        try? FileManager.default.removeItem(at: output)
        guard FileManager.default.createFile(atPath: output.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        try handle.write(contentsOf: header)

        var sequence: UInt32 = 1
        for (index, url) in segments.enumerated() {
            var bytes = [UInt8](try Data(contentsOf: url))
            guard let next = renumberFragments(&bytes, from: sequence) else {
                throw JoinError.invalidSegment(index: index)
            }
            sequence = next
            try handle.write(contentsOf: bytes)
        }
    }

    /// Rewrites the sequence number of every top-level `moof`'s `mfhd`,
    /// starting at `first`, and returns the number after the last. nil when
    /// the bytes are not a run of well-formed boxes or hold no `moof`.
    static func renumberFragments(_ bytes: inout [UInt8], from first: UInt32) -> UInt32? {
        var sequence = first
        var sawFragment = false
        var offset = 0
        while offset < bytes.count {
            guard let box = box(at: offset, in: bytes) else { return nil }
            if box.type == "moof" {
                var child = box.payloadStart
                while child < box.end {
                    guard let inner = Self.box(at: child, in: bytes, limit: box.end) else { return nil }
                    // mfhd: size, type, version + flags, sequence_number.
                    if inner.type == "mfhd", inner.payloadStart + 8 <= inner.end {
                        write(sequence, at: inner.payloadStart + 4, in: &bytes)
                        sequence &+= 1
                        sawFragment = true
                    }
                    child = inner.end
                }
            }
            offset = box.end
        }
        return sawFragment ? sequence : nil
    }

    // MARK: Boxes

    private struct Box {
        let type: String
        let payloadStart: Int
        let end: Int
    }

    private static func box(at offset: Int, in bytes: [UInt8], limit: Int? = nil) -> Box? {
        let limit = limit ?? bytes.count
        guard offset + 8 <= limit else { return nil }
        let size32 = readUInt32(at: offset, in: bytes)
        let typeBytes = bytes[(offset + 4)..<(offset + 8)]
        guard typeBytes.allSatisfy({ (0x20...0x7E).contains($0) }),
              let type = String(bytes: typeBytes, encoding: .ascii) else { return nil }
        var header = 8
        let size: Int
        switch size32 {
        case 0:
            size = limit - offset
        case 1:
            guard offset + 16 <= limit else { return nil }
            let large = (UInt64(readUInt32(at: offset + 8, in: bytes)) << 32) | UInt64(readUInt32(at: offset + 12, in: bytes))
            guard large <= UInt64(Int.max) else { return nil }
            size = Int(large)
            header = 16
        default:
            size = Int(size32)
        }
        guard size >= header, offset + size <= limit else { return nil }
        return Box(type: type, payloadStart: offset + header, end: offset + size)
    }

    private static func containsTopLevelBox(_ type: String, in bytes: [UInt8]) -> Bool {
        var offset = 0
        while offset < bytes.count, let box = box(at: offset, in: bytes) {
            if box.type == type { return true }
            offset = box.end
        }
        return false
    }

    private static func readUInt32(at offset: Int, in bytes: [UInt8]) -> UInt32 {
        (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
    }

    private static func write(_ value: UInt32, at offset: Int, in bytes: inout [UInt8]) {
        bytes[offset] = UInt8(truncatingIfNeeded: value >> 24)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 16)
        bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 8)
        bytes[offset + 3] = UInt8(truncatingIfNeeded: value)
    }
}
