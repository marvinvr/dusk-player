import Foundation
import Testing
@testable import Dusk

/// J-08b: joining an HLS fMP4 init segment and its media segments into one
/// file, with every `mfhd` renumbered across encoder restarts.
@Suite("Fragmented MP4 joiner")
struct FragmentedMP4JoinerTests {
    // MARK: Boxes

    private static func box(_ type: String, _ payload: [UInt8]) -> [UInt8] {
        let size = UInt32(8 + payload.count)
        return bigEndian(size) + Array(type.utf8) + payload
    }

    private static func bigEndian(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
    }

    private static var initSegment: [UInt8] {
        box("ftyp", Array("iso5".utf8) + [0, 0, 2, 0]) + box("moov", box("mvhd", [UInt8](repeating: 0, count: 100)))
    }

    /// `styp` + one `moof` per sequence number (each with an `mfhd` and a
    /// `traf`) + `mdat`, as the server writes a segment.
    private static func segment(sequences: [UInt32], payload: UInt8 = 0xAB) -> [UInt8] {
        var bytes = box("styp", Array("msdh".utf8) + [0, 0, 0, 0])
        for sequence in sequences {
            let mfhd = box("mfhd", [0, 0, 0, 0] + bigEndian(sequence))
            let traf = box("traf", box("tfhd", [0, 2, 0, 0x38] + bigEndian(1)))
            bytes += box("moof", mfhd + traf)
            bytes += box("mdat", [UInt8](repeating: payload, count: 16))
        }
        return bytes
    }

    /// Every `mfhd` sequence number in file order.
    private static func sequenceNumbers(in bytes: [UInt8]) -> [UInt32] {
        var numbers: [UInt32] = []
        var offset = 0
        while offset + 8 <= bytes.count {
            let size = Int(UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16 | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3]))
            let type = String(bytes: bytes[(offset + 4)..<(offset + 8)], encoding: .ascii)
            if type == "moof" {
                var child = offset + 8
                while child < offset + size {
                    let childSize = Int(UInt32(bytes[child]) << 24 | UInt32(bytes[child + 1]) << 16 | UInt32(bytes[child + 2]) << 8 | UInt32(bytes[child + 3]))
                    if String(bytes: bytes[(child + 4)..<(child + 8)], encoding: .ascii) == "mfhd" {
                        let p = child + 12
                        numbers.append(UInt32(bytes[p]) << 24 | UInt32(bytes[p + 1]) << 16 | UInt32(bytes[p + 2]) << 8 | UInt32(bytes[p + 3]))
                    }
                    child += childSize
                }
            }
            offset += size
        }
        return numbers
    }

    private static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("joiner-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: Tests

    /// Measured on jellyfin-demo: a segment fetched after an idle gap starts
    /// a new encoder whose fragments count from 1 again.
    @Test func renumbersAcrossAnEncoderRestart() throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let initURL = directory.appendingPathComponent("init.mp4")
        try Data(Self.initSegment).write(to: initURL)
        let segments = [[UInt32(1), 2], [3], [1], [2, 3]].enumerated().map { index, sequences in
            let url = directory.appendingPathComponent("\(index).m4s")
            try? Data(Self.segment(sequences: sequences)).write(to: url)
            return url
        }
        let output = directory.appendingPathComponent("joined.mp4")

        try FragmentedMP4Joiner.join(initSegment: initURL, segments: segments, to: output)

        let joined = [UInt8](try Data(contentsOf: output))
        #expect(Self.sequenceNumbers(in: joined) == [1, 2, 3, 4, 5, 6])
        // Nothing but the sequence numbers changes.
        let expectedSize = Self.initSegment.count + [[1, 2], [3], [1], [2, 3]].map { Self.segment(sequences: $0).count }.reduce(0, +)
        #expect(joined.count == expectedSize)
        #expect(Array(joined.prefix(Self.initSegment.count)) == Self.initSegment)
    }

    @Test func rejectsASegmentWithoutFragments() throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let initURL = directory.appendingPathComponent("init.mp4")
        try Data(Self.initSegment).write(to: initURL)
        let good = directory.appendingPathComponent("0.m4s")
        try Data(Self.segment(sequences: [1])).write(to: good)
        let html = directory.appendingPathComponent("1.m4s")
        try Data("<html>Error</html>".utf8).write(to: html)

        #expect(throws: FragmentedMP4Joiner.JoinError.invalidSegment(index: 1)) {
            try FragmentedMP4Joiner.join(initSegment: initURL, segments: [good, html], to: directory.appendingPathComponent("out.mp4"))
        }
    }

    @Test func rejectsAnInitSegmentWithoutMovie() throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let initURL = directory.appendingPathComponent("init.mp4")
        try Data(Self.segment(sequences: [1])).write(to: initURL)

        #expect(throws: FragmentedMP4Joiner.JoinError.invalidInitSegment) {
            try FragmentedMP4Joiner.join(initSegment: initURL, segments: [], to: directory.appendingPathComponent("out.mp4"))
        }
    }

    @Test func rejectsATruncatedBox() {
        var bytes = Self.segment(sequences: [1])
        bytes.removeLast(4)
        #expect(FragmentedMP4Joiner.renumberFragments(&bytes, from: 1) == nil)
    }
}
