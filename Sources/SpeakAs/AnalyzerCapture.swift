import AVFoundation
import CoreMedia
import Foundation
import Speech

enum AnalyzerSupport {
    case installed(SpeechTranscriber)
    case needsAsset(SpeechTranscriber)
    case unavailable

    static func check(locale: Locale) async -> Self {
        guard SpeechTranscriber.isAvailable,
              let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            return .unavailable
        }
        let transcriber = SpeechTranscriber(locale: supported, preset: .timeIndexedProgressiveTranscription)
        switch await AssetInventory.status(forModules: [transcriber]) {
        case .installed: return .installed(transcriber)
        case .supported, .downloading: return .needsAsset(transcriber)
        default: return .unavailable
        }
    }
}

struct SpeechSpan {
    let range: CMTimeRange
    let finalizationTime: CMTime
    let text: String
    let isFinal: Bool
}

struct SpeechTimeline {
    private var lastFinalEnd: CMTime?
    private var volatile: [SpeechSpan] = []

    var preview: String {
        volatile.sorted { $0.range.start < $1.range.start }.map(\.text).joined(separator: " ")
    }

    mutating func receive(_ span: SpeechSpan) -> String? {
        guard span.range.isValid, span.range.duration > .zero else { return nil }
        if let end = lastFinalEnd, span.range.start < end { return nil }
        volatile.removeAll {
            $0.range.intersection(span.range).duration > .zero || $0.range.end <= span.finalizationTime
        }
        if span.isFinal {
            lastFinalEnd = span.range.end
            return span.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        volatile.append(span)
        return nil
    }
}

enum AnalyzerCaptureFailure: LocalizedError {
    case noInput, audioConversion, bufferFull, drainTimeout, analysis

    var errorDescription: String? {
        switch self {
        case .noInput: "No usable microphone input for SpeechAnalyzer."
        case .audioConversion: "SpeechAnalyzer could not convert microphone audio."
        case .bufferFull: "SpeechAnalyzer fell behind microphone audio."
        case .drainTimeout: "SpeechAnalyzer could not finish the last audio."
        case .analysis: "SpeechAnalyzer stopped before all audio was transcribed."
        }
    }
}

@MainActor
final class AnalyzerCapture {
    private let engine = AVAudioEngine()
    private let analyzer: SpeechAnalyzer
    private let transcriber: SpeechTranscriber
    private var feeder: AudioFeed?
    private var run: Task<Void, Never>?
    private var results: Task<Void, Error>?
    private var drainDeadline: Task<Void, Never>?
    private var tapInstalled = false
    private var onEnd: ((AnalyzerCaptureFailure?) -> Void)?

    init(transcriber: SpeechTranscriber) {
        self.transcriber = transcriber
        analyzer = SpeechAnalyzer(modules: [transcriber])
    }

    func start(
        onResult: @escaping (SpeechSpan) -> Void,
        onEnd: @escaping (AnalyzerCaptureFailure?) -> Void,
        isCurrent: () -> Bool
    ) async throws {
        let input = engine.inputNode
        let naturalFormat = input.outputFormat(forBus: 0)
        guard naturalFormat.sampleRate > 0, naturalFormat.channelCount > 0,
              let format = await SpeechAnalyzer.bestAvailableAudioFormat(
                compatibleWith: [transcriber], considering: naturalFormat
              ) else { throw AnalyzerCaptureFailure.noInput }
        try await analyzer.prepareToAnalyze(in: format)
        guard isCurrent() else { throw CancellationError() }

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(64))
        let feeder = try AudioFeed(input: naturalFormat, output: format, continuation: continuation) { [weak self] in
            Task { @MainActor in self?.stop() }
        }
        self.feeder = feeder
        self.onEnd = onEnd
        let results = Task { [transcriber] in
            for try await result in transcriber.results {
                try Task.checkCancellation()
                onResult(SpeechSpan(range: result.range, finalizationTime: result.resultsFinalizationTime,
                                    text: String(result.text.characters), isFinal: result.isFinal))
            }
        }
        self.results = results
        run = Task { [weak self, analyzer] in
            do {
                if let end = try await analyzer.analyzeSequence(stream) {
                    try await analyzer.finalizeAndFinish(through: end)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
                try await results.value
                self?.complete(feeder.failure)
            } catch {
                if !Task.isCancelled { self?.complete(feeder.failure ?? .analysis) }
            }
        }

        input.installTap(onBus: 0, bufferSize: 1024, format: naturalFormat) { buffer, _ in
            feeder.receive(buffer)
        }
        tapInstalled = true
        do {
            engine.prepare()
            try engine.start()
        } catch {
            cancel()
            throw error
        }
    }

    func stop() {
        removeTap()
        feeder?.continuation.finish()
        guard onEnd != nil, drainDeadline == nil else { return }
        drainDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.complete(.drainTimeout)
        }
    }

    func cancel() {
        onEnd = nil
        cleanup()
    }

    private func complete(_ failure: AnalyzerCaptureFailure?) {
        guard let finish = onEnd else { return }
        onEnd = nil
        cleanup()
        finish(failure)
    }

    private func removeTap() {
        engine.stop()
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
    }

    private func cleanup() {
        removeTap()
        feeder?.continuation.finish()
        feeder = nil
        drainDeadline?.cancel()
        drainDeadline = nil
        results?.cancel()
        results = nil
        run?.cancel()
        run = nil
        Task { [analyzer] in await analyzer.cancelAndFinishNow() }
    }
}

/// A single audio tap owns the converter. The analysis task only reads the recorded failure.
final class AudioFeed: @unchecked Sendable {
    let continuation: AsyncStream<AnalyzerInput>.Continuation
    private let converter: AVAudioConverter?
    private let format: AVAudioFormat
    private let onFailure: @Sendable () -> Void
    private let lock = NSLock()
    private var recordedFailure: AnalyzerCaptureFailure?

    var failure: AnalyzerCaptureFailure? { lock.withLock { recordedFailure } }

    init(
        input: AVAudioFormat, output: AVAudioFormat, continuation: AsyncStream<AnalyzerInput>.Continuation,
        onFailure: @escaping @Sendable () -> Void
    ) throws {
        self.continuation = continuation
        self.onFailure = onFailure
        format = output
        converter = input == output ? nil : AVAudioConverter(from: input, to: output)
        if input != output && converter == nil { throw AnalyzerCaptureFailure.audioConversion }
    }

    func receive(_ input: AVAudioPCMBuffer) {
        guard failure == nil, input.frameLength > 0 else { return }
        let ratio = format.sampleRate / input.format.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * ratio)) + 128
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            fail(.audioConversion)
            return
        }
        if let converter {
            var error: NSError?
            var suppliedInput = false
            let status = converter.convert(to: output, error: &error) { _, inputStatus in
                guard !suppliedInput else {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                suppliedInput = true
                inputStatus.pointee = .haveData
                return input
            }
            guard status != .error, error == nil else {
                fail(.audioConversion)
                return
            }
        } else {
            output.frameLength = input.frameLength
            let source = UnsafeMutableAudioBufferListPointer(input.mutableAudioBufferList)
            let destination = UnsafeMutableAudioBufferListPointer(output.mutableAudioBufferList)
            for (from, to) in zip(source, destination) {
                guard let source = from.mData, let destination = to.mData else {
                    fail(.audioConversion)
                    return
                }
                memcpy(destination, source, Int(from.mDataByteSize))
            }
        }
        guard output.frameLength > 0 else { return }
        if case .dropped = continuation.yield(AnalyzerInput(buffer: output)) { fail(.bufferFull) }
    }

    private func fail(_ reason: AnalyzerCaptureFailure) {
        lock.withLock { recordedFailure = reason }
        continuation.finish()
        onFailure()
    }
}
