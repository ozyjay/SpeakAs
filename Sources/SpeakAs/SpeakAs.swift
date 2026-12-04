import SwiftUI
import AppKit
import AVFoundation
import Speech
import FoundationModels
import ApplicationServices
import OSLog

@MainActor
final class Capture: ObservableObject {
    @Published var format: CaptureFormat = .bullets
    @Published var custom = ""
    @Published private(set) var output = ""
    @Published var transcript = ""
    @Published var status = "Ready"
    @Published var shortcutError: String?
    @Published private(set) var insertionIssue: String?
    @Published var listening = false
    @Published var processing = false
    @Published private(set) var drainingSpeech = false
    @Published private(set) var speechIssue: String?
    @Published private(set) var canInstallSpeechAsset = false
    @Published private(set) var installingSpeechAsset = false
    @Published private(set) var pendingCount = 0
    @Published private(set) var usesMVP2: Bool?
    @Published var preferMVP2: Bool {
        didSet { defaults.set(preferMVP2, forKey: Self.mvp2Preference) }
    }
    @Published var liveInsertion = false {
        didSet {
            if !liveInsertion {
                target = nil
                insertionIssue = nil
            }
        }
    }
    @Published var typed = ""
    private static let mvp2Preference = "UseMVP2ForNewDocuments"
    private let defaults: UserDefaults
    private var engine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer(locale: .current)
    private let dictationLog: DictationLog?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var timer: Task<Void, Never>?
    private var analyzerCapture: AnalyzerCapture?
    private var timeline = SpeechTimeline()
    private var adaptive = AdaptiveRevisionBuffer()
    private var revisionTimer: Task<Void, Never>?
    private var missingAsset: SpeechTranscriber?
    private var useLegacyNextTime = false
    private struct Work {
        let sources: [RevisionSource]
        let presentation: RevisionPresentation
    }

    private var queue = RevisionQueue<Work>()
    private var inFlight: Work?
    private var blocked = false
    private var nextSourceID = 1
    private var semantic = SemanticSession()
    private let semanticRevision: SemanticRevision
    private var worker: Task<Void, Never>?
    private var target: ManagedTarget?
    private var generation = UUID()
    private var recognitionID = UUID()
    private var history = RevisionHistory()
    private var revision = RevisionSnapshot()
    private var activePresentation: RevisionPresentation?
    private var starting = false
    private var tapInstalled = false

    init(
        defaults: UserDefaults = .standard,
        inference: any SemanticInference = LocalSemanticInference(),
        dictationLog: DictationLog? = DictationLog.developmentLog()
    ) {
        self.defaults = defaults
        preferMVP2 = defaults.bool(forKey: Self.mvp2Preference)
        semanticRevision = SemanticRevision(inference: inference)
        self.dictationLog = dictationLog
    }

    func toggle() { if listening { stop() } else if !starting && !drainingSpeech { Task { await start() } } }
    func start() async {
        guard !starting, !listening, !drainingSpeech, !processing else {
            Diagnostics.capture.info("Capture start ignored while busy")
            return
        }
        Diagnostics.capture.notice("Capture requested (live insertion: \(self.liveInsertion))")
        starting = true; defer { starting = false }
        let captureGeneration = generation
        let useMVP2 = usesMVP2 ?? preferMVP2
        speechIssue = nil
        if !useMVP2, SystemLanguageModel.default.availability != .available {
            Diagnostics.capture.warning("Capture blocked: local model unavailable")
            status = "Enable Apple Intelligence and wait for its model to become available."
            return
        }
        guard let presentation = RevisionPresentation(format: format, custom: custom) else {
            status = "Enter custom format instructions."
            return
        }
        if useMVP2 && atBacklogLimit {
            status = "Pending input is full. Retry or copy pending input before clearing."
            return
        }
        pinInsertionTarget { try ManagedTarget() }
        let microphone = await AVCaptureDevice.requestAccess(for: .audio)
        guard generation == captureGeneration else { return }
        guard microphone else {
            target = nil
            status = "Microphone permission denied. Use typed input or allow it in System Settings."
            return
        }
        if useMVP2 && !useLegacyNextTime {
            let support = await AnalyzerSupport.check(locale: .current)
            guard generation == captureGeneration else { return }
            missingAsset = nil
            canInstallSpeechAsset = false
            switch support {
            case .installed(let transcriber):
                let path = AnalyzerCapture(transcriber: transcriber)
                let id = UUID()
                recognitionID = id
                analyzerCapture = path
                timeline = SpeechTimeline()
                activePresentation = presentation
                let previousEngine = usesMVP2
                usesMVP2 = true
                do {
                    try await path.start(
                        onResult: { [weak self] result in self?.receiveSpeech(result, id: id) },
                        onEnd: { [weak self] failure in self?.endAnalyzer(id: id, failure: failure) },
                        isCurrent: { self.generation == captureGeneration && self.recognitionID == id }
                    )
                    guard generation == captureGeneration, recognitionID == id else { return }
                    listening = true
                    status = "Listening…"
                    return
                } catch {
                    guard generation == captureGeneration else { return }
                    analyzerCapture = nil
                    usesMVP2 = previousEngine
                    speechIssue = "SpeechAnalyzer could not start. Trying on-device legacy recognition."
                }
            case .needsAsset(let transcriber):
                missingAsset = transcriber
                canInstallSpeechAsset = true
                speechIssue = "Install the Apple speech asset to use SpeechAnalyzer."
            case .unavailable:
                speechIssue = "SpeechAnalyzer is unavailable for this device or locale."
            }
        }
        useLegacyNextTime = false
        guard let recognizer, recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            target = nil
            status = "On-device speech recognition is unavailable. Use typed input."
            return
        }
        let speech = await withCheckedContinuation { continuation in SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) } }
        guard generation == captureGeneration else { return }
        guard speech == .authorized else {
            target = nil
            status = "Speech recognition permission denied. Use typed input or allow it in System Settings."
            return
        }
        usesMVP2 = useMVP2
        activePresentation = presentation
        listening = true
        beginSegment()
    }

    func installSpeechAsset() async {
        guard let missingAsset, !installingSpeechAsset, !listening, !drainingSpeech else { return }
        installingSpeechAsset = true
        defer { installingSpeechAsset = false }
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [missingAsset]) {
                try await request.downloadAndInstall()
            }
            guard await AssetInventory.status(forModules: [missingAsset]) == .installed else {
                speechIssue = "The Apple speech asset is unavailable. Try installing it again."
                return
            }
            self.missingAsset = nil
            canInstallSpeechAsset = false
            speechIssue = "Speech asset installed for the next recording."
        } catch {
            speechIssue = "Apple speech asset installation failed. Try again or use typed input."
        }
    }

    private func receiveSpeech(_ span: SpeechSpan, id: UUID) {
        guard recognitionID == id, analyzerCapture != nil else { return }
        let previousPreview = timeline.preview
        let final = timeline.receive(span)
        transcript = timeline.preview
        if let final, !final.isEmpty {
            let texts = final.utf8.count > SemanticRequest.inputBytes ? RevisionEvidence.sentences(in: final) : [final]
            for text in texts.isEmpty ? [final] : texts {
                let accepted = source(text, origin: .finalSpeech)
                if adaptive.wouldOverflow(with: accepted) { flushAdaptive() }
                adaptive.append(accepted, at: .now)
            }
            updatePendingCount()
            if atBacklogLimit && !drainingSpeech {
                speechIssue = "Capture stopped at the pending input limit. You can copy the retained input."
                stop()
            }
        } else if previousPreview != transcript && !span.isFinal {
            adaptive.schedule(at: .now, preview: transcript)
        }
        if !drainingSpeech { scheduleAdaptive(id: id) }
    }

    private func scheduleAdaptive(id: UUID) {
        revisionTimer?.cancel()
        guard let deadline = adaptive.deadline else { return }
        let clock = ContinuousClock()
        revisionTimer = Task { [weak self] in
            try? await clock.sleep(until: deadline)
            guard !Task.isCancelled, let self, self.recognitionID == id else { return }
            self.flushAdaptive()
        }
    }

    private func flushAdaptive() {
        revisionTimer?.cancel()
        revisionTimer = nil
        enqueue(adaptive.take())
    }

    private func endAnalyzer(id: UUID, failure: AnalyzerCaptureFailure?) {
        guard recognitionID == id, analyzerCapture != nil else { return }
        analyzerCapture = nil
        recognitionID = UUID()
        listening = false
        drainingSpeech = false
        transcript = ""
        flushAdaptive()
        if let failure {
            useLegacyNextTime = true
            speechIssue = "\(failure.localizedDescription) Start again to try on-device legacy recognition."
        }
        if !blocked { status = processing ? "Finishing…" : "Ready" }
    }

    private func beginSegment() {
        guard listening, let recognizer else { return }
        let id = UUID(); recognitionID = id
        let req = SFSpeechAudioBufferRecognitionRequest(); req.requiresOnDeviceRecognition = true; req.shouldReportPartialResults = true
        request = req; transcript = ""
        let input = engine.inputNode
        let audioFormat = input.outputFormat(forBus: 0)
        guard audioFormat.sampleRate > 0, audioFormat.channelCount > 0 else {
            request = nil
            Diagnostics.capture.warning("No usable microphone input")
            listening = false
            status = "No usable microphone input."
            return
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: audioFormat) { buffer, _ in req.append(buffer) }; tapInstalled = true
        recognition = recognizer.recognitionTask(with: req) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal ?? false
            let failure = error?.localizedDescription
            Task { @MainActor in
                guard let self, self.listening, self.recognitionID == id else { return }
                if let text, !text.isEmpty, text != self.transcript {
                    self.transcript = text; self.schedulePause(id)
                }
                if final { self.finishSegment(restart: true) }
                else if let failure {
                    Diagnostics.capture.warning("Speech recognition failed")
                    self.finishSegment(restart: false)
                    self.status = failure
                }
            }
        }
        do {
            engine.prepare()
            try engine.start()
            Diagnostics.capture.info("Speech segment started")
            status = "Listening…"
        }
        catch {
            Diagnostics.capture.warning("Audio engine failed to start")
            finishSegment(restart: false)
            status = error.localizedDescription
        }
    }
    private func schedulePause(_ id: UUID) {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let self, self.recognitionID == id, self.listening else { return }
            self.finishSegment(restart: true)
        }
    }
    private func finishSegment(restart: Bool) {
        discardLegacySegment()
        let phrase = transcript.trimmingCharacters(in: .whitespacesAndNewlines); transcript = ""
        Diagnostics.capture.info("Speech segment ended (recognised speech: \(!phrase.isEmpty), restart: \(restart))")
        if !phrase.isEmpty {
            enqueue([source(phrase, origin: .legacySegment)])
        }
        if usesMVP2 == true && atBacklogLimit {
            listening = false
            speechIssue = "Capture stopped at the pending input limit. You can copy the retained input."
        }
        if restart && listening { beginSegment() } else { listening = false }
    }

    private func discardLegacySegment() {
        recognitionID = UUID()
        timer?.cancel()
        timer = nil
        engine.stop()
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        request?.endAudio()
        recognition?.cancel()
        request = nil
        recognition = nil
    }
    func stop() {
        guard listening else { return }
        if let analyzerCapture {
            listening = false
            drainingSpeech = true
            revisionTimer?.cancel()
            analyzerCapture.stop()
        } else {
            finishSegment(restart: false)
        }
        if !blocked { status = processing || drainingSpeech ? "Finishing…" : "Ready" }
    }

    func submitTyped() {
        guard !starting, !listening, !drainingSpeech else { return }
        guard let presentation = RevisionPresentation(format: format, custom: custom) else {
            status = "Enter custom format instructions."
            return
        }
        let phrase = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty else { return }
        if (usesMVP2 ?? preferMVP2) && atBacklogLimit {
            status = "Pending input is full. Retry or copy pending input before clearing."
            return
        }
        usesMVP2 = usesMVP2 ?? preferMVP2
        activePresentation = presentation
        typed = ""
        enqueue([source(phrase, origin: .typed)])
    }

    private func source(_ text: String, origin: RevisionSource.Origin) -> RevisionSource {
        defer { nextSourceID += 1 }
        let source = RevisionSource(id: nextSourceID, origin: origin, text: text)
        do {
            try dictationLog?.appendInput(source, document: generation)
        } catch {
            Diagnostics.capture.error("Could not write the development dictation log")
        }
        return source
    }

    private var pendingSources: [RevisionSource] {
        (inFlight?.sources ?? []) + queue.entries.flatMap(\.sources) + adaptive.sources + semantic.deferred.map(\.source)
    }

    private var atBacklogLimit: Bool {
        let sources = pendingSources
        return sources.count >= 32 || sources.reduce(0, { $0 + $1.text.utf8.count }) >= 16_384
    }

    private func updatePendingCount() { pendingCount = pendingSources.count }

    private func logState(
        _ outcome: DictationLog.Outcome, sourceIDs: [Int] = [], error: String? = nil,
        document: UUID? = nil, usedMVP2: Bool? = nil
    ) {
        guard let dictationLog else { return }
        let state = DictationLog.State(
            document: document ?? generation, outcome: outcome,
            engine: (usedMVP2 ?? usesMVP2).map { $0 ? "MVP2" : "MVP1" },
            sourceIDs: sourceIDs, pendingSourceIDs: Set(pendingSources.map(\.id)).sorted(),
            deferred: semantic.deferred.map(DictationLog.State.Deferred.init),
            format: revision.presentation?.format.rawValue, items: revision.document.items.map(DictationLog.State.Item.init),
            output: revision.output, error: error, insertionIssue: insertionIssue
        )
        do {
            try dictationLog.appendState(state)
        } catch {
            Diagnostics.capture.error("Could not write the development dictation log")
        }
    }

    private func enqueue(_ sources: [RevisionSource]) {
        guard !sources.isEmpty, let presentation = activePresentation else { return }
        queue.append(Work(sources: sources, presentation: presentation))
        updatePendingCount()
        if blocked { logState(.queued, sourceIDs: sources.map(\.id)) }
        startWorkerIfNeeded()
    }

    private func startWorkerIfNeeded() {
        guard worker == nil, !blocked, !queue.isEmpty else { return }
        let id = generation; processing = true
        worker = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled, self.generation == id, let work = self.queue.popFirst() {
                self.inFlight = work
                let previous = self.revision
                let sourceIDs = work.sources.map(\.id)
                var deferred = false
                do {
                    if self.usesMVP2 == true {
                        let base = self.semantic
                        let result = try await self.semanticRevision.revise(
                            previous, session: base, batch: work.sources, presentation: work.presentation
                        )
                        guard !Task.isCancelled, self.generation == id, self.semantic.stamp == base.stamp else { return }
                        self.semantic = result.session
                        deferred = result.session.deferred.contains { pending in
                            !base.deferred.contains { $0.source == pending.source }
                        }
                        if deferred {
                            self.status = "Some input needs clarification. Name the item to change."
                        } else if result.session.deferred.isEmpty && !base.deferred.isEmpty {
                            self.status = self.listening ? "Listening…" : "Ready"
                        }
                        self.commitRevision(result.snapshot)
                    } else {
                        let next = try await RevisionEngine.revise(
                            previous, with: work.sources[0].text, presentation: work.presentation
                        ) {
                            guard !Task.isCancelled, self.generation == id else { return }
                            deferred = true
                            self.status = "Several items match. Name the item to change."
                        }
                        guard !Task.isCancelled, self.generation == id else { return }
                        self.commitRevision(next)
                    }
                    self.inFlight = nil
                    self.updatePendingCount()
                    let changed = self.revision.document != previous.document || self.revision.output != previous.output
                    self.logState(changed ? .committed : (deferred ? .deferred : .unchanged), sourceIDs: sourceIDs)
                } catch {
                    guard !Task.isCancelled, self.generation == id else { return }
                    self.queue.requeueFront(work)
                    self.inFlight = nil
                    self.blocked = true
                    self.updatePendingCount()
                    Diagnostics.capture.warning("Document revision failed; input retained for retry")
                    self.status = "Revision failed. \(error.localizedDescription) Retry or copy pending input."
                    self.logState(.failed, sourceIDs: sourceIDs, error: error.localizedDescription)
                    break
                }
            }
            if self.generation == id {
                self.processing = false
                self.worker = nil
                if !self.listening, !self.drainingSpeech, self.status == "Finishing…" { self.status = "Ready" }
            }
        }
    }
    func pinInsertionTarget(_ acquire: () throws -> ManagedTarget) {
        target = nil
        insertionIssue = nil
        guard liveInsertion else {
            Diagnostics.insertion.info("No target pinned: live insertion is off")
            return
        }
        do {
            target = try acquire()
            Diagnostics.insertion.notice("Target pinned")
        } catch {
            reportInsertionFailure(error as? InsertionFailure ?? .unreadableText)
        }
    }

    func commitRevision(_ next: RevisionSnapshot) {
        _ = history.record(previous: revision, next: next)
        revision = next
        publishOutput(next.output)
    }

    private func publishOutput(_ text: String) {
        guard text != output else {
            Diagnostics.capture.info("Revision left rendered output unchanged")
            return
        }
        output = text
        Diagnostics.capture.info("Rendered output updated")
        guard liveInsertion, let target else { return }
        if target.replace(with: text) {
            Diagnostics.insertion.notice("Replacement verified")
        } else {
            self.target = nil
            reportInsertionFailure(target.failure ?? .textWriteFailed)
        }
    }

    private func reportInsertionFailure(_ failure: InsertionFailure) {
        insertionIssue = "Live insertion stopped. \(failure.message) Use Copy."
        Diagnostics.insertion.warning("Insertion stopped: \(failure.rawValue, privacy: .public)")
    }

    func retry() {
        guard !processing, let next = queue.entries.first else { return }
        blocked = false
        status = listening ? "Listening…" : "Finishing…"
        logState(.retry, sourceIDs: next.sources.map(\.id))
        startWorkerIfNeeded()
    }
    func copy() { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(output, forType: .string); status = "Copied" }
    func copyPending() {
        let text = pendingSources.sorted(by: { $0.id < $1.id }).map(\.text).joined(separator: "\n")
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func undo() {
        guard !listening, !drainingSpeech, !processing, var previous = history.undo() else { return }
        if usesMVP2 == true {
            previous.document.reserveIDs(from: revision.document)
            semantic.advanceRevision()
        }
        revision = previous
        publishOutput(previous.output)
        logState(.undo)
    }
    func clear() {
        let clearedDocument = generation
        let clearedEngine = usesMVP2
        generation = UUID()
        recognitionID = UUID()
        if let analyzerCapture {
            analyzerCapture.cancel()
            self.analyzerCapture = nil
        } else if listening { discardLegacySegment() }
        listening = false
        drainingSpeech = false
        timeline = SpeechTimeline()
        adaptive = AdaptiveRevisionBuffer()
        revisionTimer?.cancel()
        revisionTimer = nil
        useLegacyNextTime = false
        worker?.cancel()
        worker = nil
        queue.removeAll()
        inFlight = nil
        blocked = false
        nextSourceID = 1
        semantic = SemanticSession()
        usesMVP2 = nil
        updatePendingCount()
        processing = false
        history.removeAll()
        revision = RevisionSnapshot()
        activePresentation = nil
        target = nil
        insertionIssue = nil
        speechIssue = nil
        output = ""
        typed = ""
        transcript = ""
        status = "Ready"
        logState(.clear, document: clearedDocument, usedMVP2: clearedEngine)
    }
}

@MainActor
final class SpeakAsDelegate: NSObject, NSApplicationDelegate {
    let capture = Capture()
    private lazy var shortcut = GlobalShortcut { [weak self] in self?.capture.toggle() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let status = shortcut.register()
        if status != 0 {
            Diagnostics.shortcut.warning("Hot-key registration failed (\(status))")
            capture.shortcutError = "Shortcut unavailable (macOS error \(status)). Use Start listening."
        } else {
            Diagnostics.shortcut.notice("Hot key registered")
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        shortcut.unregister()
    }
}

@main
struct SpeakAsApp: App {
    @NSApplicationDelegateAdaptor(SpeakAsDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra("SpeakAs", systemImage: "waveform") {
            CapturePanel(capture: delegate.capture)
        }.menuBarExtraStyle(.window)
    }
}

private struct CapturePanel: View {
    @ObservedObject var capture: Capture

    var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                Text("SpeakAs").font(.title2.bold())
                Text("Speak freely. Capture in any form.").foregroundStyle(.secondary)
                Picker("Format", selection: $capture.format) { ForEach(CaptureFormat.allCases) { Text($0.rawValue).tag($0) } }.disabled(capture.listening || capture.drainingSpeech || capture.processing)
                if capture.format == .custom { TextField("Format instructions", text: $capture.custom).disabled(capture.listening || capture.drainingSpeech || capture.processing) }
                Toggle("Use MVP2 for new documents", isOn: $capture.preferMVP2)
                if let active = capture.usesMVP2, active != capture.preferMVP2 {
                    Text("Revision engine changes after Clear.").font(.caption)
                }
                Toggle("Live insertion (experimental)", isOn: $capture.liveInsertion).disabled(capture.listening || capture.drainingSpeech || capture.processing)
                Button("Request Accessibility permission") { AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) }
                Button(capture.listening ? "Stop listening" : "Start listening") { capture.toggle() }
                    .disabled(capture.drainingSpeech || (capture.processing && !capture.listening))
                if capture.canInstallSpeechAsset {
                    Button(capture.installingSpeechAsset ? "Installing speech asset…" : "Install speech asset") {
                        Task { await capture.installSpeechAsset() }
                    }
                    .disabled(capture.installingSpeechAsset || capture.listening || capture.drainingSpeech)
                }
                Text(capture.shortcutError ?? "Shortcut: \(GlobalShortcut.label) (start from target app)").font(.caption)
                Text(capture.status).font(.caption).foregroundStyle(.secondary)
                if let issue = capture.speechIssue { Text(issue).font(.caption).foregroundStyle(.secondary) }
                if let issue = capture.insertionIssue { Text(issue).font(.caption).foregroundStyle(.secondary) }
                if capture.processing || capture.drainingSpeech { ProgressView().controlSize(.small) }
                Text(capture.transcript).foregroundStyle(.secondary).font(.caption)
                ScrollView { Text(capture.output.isEmpty ? "Your captured content appears here." : capture.output).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }.frame(minHeight: 130, maxHeight: 280)
                HStack { TextField("Or type a phrase to test", text: $capture.typed).onSubmit { capture.submitTyped() }; Button("Apply") { capture.submitTyped() }.disabled(capture.listening || capture.drainingSpeech) }
                HStack { Button("Copy") { capture.copy() }; Button("Undo") { capture.undo() }.disabled(capture.listening || capture.drainingSpeech || capture.processing); Button("Retry") { capture.retry() }; Button("Clear") { capture.clear() } }
                if capture.pendingCount > 0, capture.usesMVP2 == true {
                    Button("Copy pending input (\(capture.pendingCount))") { capture.copyPending() }
                }
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }.padding().frame(width: 390)
    }
}
