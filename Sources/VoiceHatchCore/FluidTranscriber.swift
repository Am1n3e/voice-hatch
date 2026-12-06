import CoreML
import FluidAudio
import Foundation

/// English-only incremental Parakeet EOU recognition. Loads once and maintains
/// encoder/decoder state across input chunks, then flushes the tail on stop.
public actor FluidTranscriber: StreamingTranscriber {
    private var manager: StreamingEouAsrManager?
    private var busy = false

    public init() {}

    public func prepare() async throws {
        try await acquire()
        defer { busy = false }
        if manager != nil { return }

        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        let recognizer = StreamingEouAsrManager(configuration: configuration, chunkSize: .ms320)
        try await recognizer.loadModels()
        try Task.checkCancellation()
        manager = recognizer
    }

    public func transcribe(
        _ chunks: AudioChunks,
        partial: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> String {
        try await acquire()
        defer { busy = false }
        guard let manager else { throw ConfigurationError("Streaming model not loaded") }
        await manager.reset()
        // Give the causal encoder a short initial context even if speech
        // begins immediately after pressing the shortcut.
        await manager.injectSilence(0.16)
        var previous = ""
        do {
            for try await chunk in chunks {
                try Task.checkCancellation()
                _ = try await manager.process(audioBuffer: chunk.buffer)
                let text = await manager.getPartialTranscript()
                if text != previous {
                    previous = text
                    await partial(text)
                }
            }
            try Task.checkCancellation()
            // Flush the encoder's lookahead with silence so the last spoken
            // word can be decoded even when stopping mid-utterance.
            await manager.injectSilence(0.64)
            try await manager.processBufferedAudio()
            try Task.checkCancellation()
            let text = try await manager.finish().trimmingCharacters(in: .whitespacesAndNewlines)
            try Task.checkCancellation()
            await manager.reset()
            return text
        } catch {
            await manager.reset()
            throw error
        }
    }

    // CoreML may finish a canceled inference asynchronously. Never reset a model
    // while another operation is still using its encoder/decoder state.
    private func acquire() async throws {
        while busy { try await Task.sleep(nanoseconds: 50_000_000) }
        try Task.checkCancellation()
        busy = true
    }
}
