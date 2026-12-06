import AVFoundation
import Foundation

/// Each buffer is copied before the audio tap returns and then transferred to
/// the single streaming recognizer. It is never mutated after enqueueing.
public struct AudioChunk: @unchecked Sendable {
    public let buffer: AVAudioPCMBuffer

    public init(copying source: AVAudioPCMBuffer) throws {
        guard let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else {
            throw ConfigurationError("Could not allocate audio buffer")
        }
        copy.frameLength = source.frameLength
        let sourceBuffers = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
        let copyBuffers = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        guard sourceBuffers.count == copyBuffers.count else {
            throw ConfigurationError("Audio buffer layout changed")
        }
        for index in sourceBuffers.indices {
            guard let src = sourceBuffers[index].mData, let dst = copyBuffers[index].mData,
                  copyBuffers[index].mDataByteSize >= sourceBuffers[index].mDataByteSize else {
                throw ConfigurationError("Invalid audio buffer")
            }
            memcpy(dst, src, Int(sourceBuffers[index].mDataByteSize))
        }
        buffer = copy
    }
}

public typealias AudioChunks = AsyncThrowingStream<AudioChunk, Error>

@MainActor
public protocol RecordingSource {
    func start(inputDevice: String) async throws -> AudioChunks
    /// Stop capturing microphone samples without ending the stream.
    func pause()
    func resume() throws
    func stop()
    func cancel()
    func meter() -> [Double]
    var hasSignal: Bool { get }
}

/// Fit whole recent words to a measured line rather than a fixed character count.
/// For a single unusually long word, retain its trailing characters.
public enum TranscriptTail {
    public static func fit(_ transcript: String, maxWidth: Double, measure: (String) -> Double) -> String {
        guard maxWidth > 0 else { return "" }
        let words = transcript.split(whereSeparator: \.isWhitespace)
        var suffix = ""
        for word in words.reversed() {
            let candidate = suffix.isEmpty ? String(word) : "\(word) \(suffix)"
            if measure(candidate) <= maxWidth {
                suffix = candidate
            } else if suffix.isEmpty {
                for character in word.reversed() {
                    let candidate = String(character) + suffix
                    if measure(candidate) > maxWidth { break }
                    suffix = candidate
                }
                break
            } else {
                break
            }
        }
        return suffix
    }
}
