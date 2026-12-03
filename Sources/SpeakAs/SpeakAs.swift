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
    @Published var liveInsertion = false {
        didSet {
            if !liveInsertion {
                target = nil
                insertionIssue = nil
            }
        }
    }
    @Published var typed = ""
    private var engine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer(locale: .current)
    private let dictationLog = DictationLog.developmentLog()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var timer: Task<Void, Never>?
    private var queue = RevisionQueue()
    private var worker: Task<Void, Never>?
    private var target: ManagedTarget?
    private var generation = UUID()
    private var recognitionID = UUID()
    private var history = RevisionHistory()
    private var revision = RevisionSnapshot()
    private var activePresentation: RevisionPresentation?
    private var starting = false
    private var tapInstalled = false

    func toggle() { if listening { stop() } else if !starting { Task { await start() } } }
    func start() async {
        guard !starting, !listening, !processing else {
            Diagnostics.capture.info("Capture start ignored while busy")
            return
        }
        Diagnostics.capture.notice("Capture requested (live insertion: \(self.liveInsertion))")
        starting = true; defer { starting = false }
        guard case .available = SystemLanguageModel.default.availability else {
            Diagnostics.capture.warning("Capture blocked: local model unavailable")
            status = "Enable Apple Intelligence and wait for its model to become available."
            return
        }
        guard let recognizer, recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            Diagnostics.capture.warning("Capture blocked: on-device speech recognition unavailable")
            status = "On-device speech recognition unavailable for this locale."
            return
        }
        guard let presentation = RevisionPresentation(format: format, custom: custom) else {
            status = "Enter custom format instructions."
            return
        }
        pinInsertionTarget { try ManagedTarget() }
        let speech = await withCheckedContinuation { continuation in SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) } }
        guard speech == .authorized, await AVCaptureDevice.requestAccess(for: .audio) else {
            target = nil
            Diagnostics.capture.warning("Capture blocked: microphone or speech permission denied")
            status = "Microphone or speech permission denied."
            return
        }
        activePresentation = presentation
        listening = true
        beginSegment()
    }
    private func beginSegment() {
        guard listening, let recognizer else { return }
        let id = UUID(); recognitionID = id
        let req = SFSpeechAudioBufferRecognitionRequest(); req.requiresOnDeviceRecognition = true; req.shouldReportPartialResults = true
        request = req; transcript = ""
        let input = engine.inputNode
        let audioFormat = input.outputFormat(forBus: 0)
        guard audioFormat.sampleRate > 0, audioFormat.channelCount > 0 else {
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
        recognitionID = UUID(); timer?.cancel(); timer = nil
        engine.stop(); if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        request?.endAudio(); recognition?.cancel(); request = nil; recognition = nil
        let phrase = transcript.trimmingCharacters(in: .whitespacesAndNewlines); transcript = ""
        Diagnostics.capture.info("Speech segment ended (recognised speech: \(!phrase.isEmpty), restart: \(restart))")
        if !phrase.isEmpty {
            do {
                try dictationLog?.append(phrase)
            } catch {
                Diagnostics.capture.error("Could not write the development dictation log")
            }
            enqueue(phrase)
        }
        if restart && listening { beginSegment() } else { listening = false }
    }
    func stop() { guard listening else { return }; finishSegment(restart: false); status = processing ? "Finishing…" : "Ready" }
    func submitTyped() {
        guard !starting, !listening else { return }
        guard let presentation = RevisionPresentation(format: format, custom: custom) else {
            status = "Enter custom format instructions."
            return
        }
        let phrase = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty else { return }
        activePresentation = presentation
        typed = ""
        enqueue(phrase)
    }
    private func enqueue(_ phrase: String) {
        queue.append(phrase)
        startWorkerIfNeeded()
    }
    private func startWorkerIfNeeded() {
        guard worker == nil, !queue.isEmpty, let presentation = activePresentation else { return }
        let id = generation; processing = true
        worker = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled, self.generation == id, let phrase = self.queue.popFirst() {
                let previous = self.revision
                do {
                    let next = try await RevisionEngine.revise(previous, with: phrase, presentation: presentation) {
                        guard !Task.isCancelled, self.generation == id else { return }
                        self.status = "Several items match. Name the item to change."
                    }
                    guard !Task.isCancelled, self.generation == id else { return }
                    self.commitRevision(next)
                } catch {
                    guard !Task.isCancelled, self.generation == id else { return }
                    self.queue.requeueFront(phrase)
                    Diagnostics.capture.warning("Document revision failed; phrase retained for retry")
                    self.status = "Revision failed: \(error.localizedDescription). Retry or clear."
                    break
                }
            }
            if self.generation == id {
                self.processing = false
                self.worker = nil
                if !self.listening, self.status == "Finishing…" { self.status = "Ready" }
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

    func retry() { guard !processing, !queue.isEmpty else { return }; startWorkerIfNeeded() }
    func copy() { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(output, forType: .string); status = "Copied" }
    func undo() {
        guard !listening, !processing, let previous = history.undo() else { return }
        revision = previous
        publishOutput(previous.output)
    }
    func clear() {
        guard !starting else { return }
        if listening { stop() }
        generation = UUID()
        worker?.cancel()
        worker = nil
        queue.removeAll()
        processing = false
        history.removeAll()
        revision = RevisionSnapshot()
        activePresentation = nil
        target = nil
        insertionIssue = nil
        output = ""
        transcript = ""
        status = "Ready"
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
                Picker("Format", selection: $capture.format) { ForEach(CaptureFormat.allCases) { Text($0.rawValue).tag($0) } }.disabled(capture.listening || capture.processing)
                if capture.format == .custom { TextField("Format instructions", text: $capture.custom).disabled(capture.listening || capture.processing) }
                Toggle("Live insertion (experimental)", isOn: $capture.liveInsertion).disabled(capture.listening || capture.processing)
                Button("Request Accessibility permission") { AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) }
                Button(capture.listening ? "Stop listening" : "Start listening") { capture.toggle() }.disabled(capture.processing && !capture.listening)
                Text(capture.shortcutError ?? "Shortcut: \(GlobalShortcut.label) (start from target app)").font(.caption)
                Text(capture.status).font(.caption).foregroundStyle(.secondary)
                if let issue = capture.insertionIssue { Text(issue).font(.caption).foregroundStyle(.secondary) }
                if capture.processing { ProgressView().controlSize(.small) }
                Text(capture.transcript).foregroundStyle(.secondary).font(.caption)
                ScrollView { Text(capture.output.isEmpty ? "Your captured content appears here." : capture.output).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }.frame(minHeight: 130, maxHeight: 280)
                HStack { TextField("Or type a phrase to test", text: $capture.typed).onSubmit { capture.submitTyped() }; Button("Apply") { capture.submitTyped() }.disabled(capture.listening || capture.processing) }
                HStack { Button("Copy") { capture.copy() }; Button("Undo") { capture.undo() }.disabled(capture.listening || capture.processing); Button("Retry") { capture.retry() }; Button("Clear") { capture.clear() } }
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }.padding().frame(width: 390)
    }
}
