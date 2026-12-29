import CoreMedia
import CoreVideo
import Foundation
import Network
import VideoToolbox

/// scrcpy 4 sends H.264 access units in Annex B format. VideoToolbox wants
/// length-prefixed NAL units and a new format description on each rotation.
nonisolated final class AndroidVideo {
    private var format: CMVideoFormatDescription?
    private var decoder: VTDecompressionSession?

    deinit {
        if let decoder { VTDecompressionSessionInvalidate(decoder) }
    }

    @concurrent func read(_ socket: NWConnection, frame: @escaping @Sendable (CVPixelBuffer) -> Void) async throws {
        while !Task.isCancelled {
            let header = try await socket.readExactly(12)
            // Session metadata carries the new dimensions. The decoded frame
            // also has them, and that's when the view should actually resize.
            if header[0] & 0x80 != 0 { continue }
            let length = header.suffix(4).reduce(0) { $0 << 8 | Int($1) }
            guard (1...16_777_216).contains(length) else { throw SimulatorError("Invalid Android video packet.") }
            let bytes = try await socket.readExactly(length)
            let units = Self.units(bytes)
            if header[0] & 0x40 != 0 {
                let parameters = units.filter { [7, 8].contains($0[0] & 31) }
                let format = try CMVideoFormatDescription(h264ParameterSets: parameters)
                self.format = format
                if let decoder { VTDecompressionSessionInvalidate(decoder) }
                let attributes: [CFString: Any] = [
                    kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferIOSurfacePropertiesKey: [:] as NSDictionary,
                ]
                let status = VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                    imageBufferAttributes: attributes as CFDictionary, outputCallback: nil, decompressionSessionOut: &decoder)
                guard status == noErr else { throw SimulatorError("Couldn't create the Android video decoder (\(status)).") }
                continue
            }
            guard let format, let decoder else { throw SimulatorError("Missing Android video configuration.") }
            var data = Data()
            for unit in units {
                data.appendBigEndian(UInt32(unit.count))
                data.append(unit)
            }
            let block = try CMBlockBuffer(length: data.count)
            try data.withUnsafeBytes { try block.replaceDataBytes(with: $0) }
            let sample = try CMSampleBuffer(dataBuffer: block, formatDescription: format, numSamples: 1,
                                            sampleTimings: [], sampleSizes: [data.count])
            let status = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
                status, _, image, _, _ in
                if status == noErr, let image { frame(image) }
            }
            guard status == noErr else { throw SimulatorError("Couldn't decode Android video (\(status)).") }
        }
    }

    private static func units(_ bytes: Data) -> [Data] {
        let marker = Data([0, 0, 1])
        var units: [Data] = []
        var start = 0
        while let match = bytes.range(of: marker, in: start..<bytes.endIndex) {
            let end = match.lowerBound
            if end > start {
                let limit = bytes[end - 1] == 0 ? end - 1 : end
                if start < limit { units.append(bytes.subdata(in: start..<limit)) }
            }
            start = match.upperBound
        }
        if start < bytes.endIndex { units.append(bytes.subdata(in: start..<bytes.endIndex)) }
        return units
    }
}

extension NWConnection {
    nonisolated func readExactly(_ length: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            receive(minimumIncompleteLength: length, maximumLength: length) { data, _, _, error in
                if let data, data.count == length { continuation.resume(returning: data) }
                else { continuation.resume(throwing: error ?? SimulatorError("The Android video connection closed.")) }
            }
        }
    }
}

extension Data {
    nonisolated mutating func appendBigEndian<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}
