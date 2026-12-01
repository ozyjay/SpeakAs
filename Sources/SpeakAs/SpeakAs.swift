import SwiftUI
import AppKit
import AVFoundation
import Speech
import FoundationModels
import ApplicationServices

@MainActor
final class Capture: ObservableObject {
    @Published var format: CaptureFormat = .bullets
    @Published var custom = ""
    @Published private(set) var output = ""
    @Published var transcript = ""
    @Published var status = "Ready"
    @Published var listening = false
    @Published var processing = false
    @Published var liveInsertion = false {
        didSet {
            if !liveInsertion { target = nil }
        }
    }
    @Published var typed = ""
    private var engine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer(locale: .current)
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
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var starting = false
    private var tapInstalled = false

    func installShortcut() {
        guard globalMonitor == nil else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if Self.matches(event) { Task { @MainActor in self?.toggle() } }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if Self.matches(event) { Task { @MainActor in self?.toggle() }; return nil }
            return event
        }
    }
    nonisolated static func matches(_ event: NSEvent) -> Bool {
        !event.isARepeat && event.keyCode == 49 && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.control, .option]
    }
    func toggle() { if listening { stop() } else if !starting { Task { await start() } } }
    func start() async {
        guard !starting, !listening, !processing else { return }
        starting = true; defer { starting = false }
        guard case .available = SystemLanguageModel.default.availability else { status = "Enable Apple Intelligence and wait for its model to become available."; return }
        guard let recognizer, recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else { status = "On-device speech recognition unavailable for this locale."; return }
        guard let presentation = RevisionPresentation(format: format, custom: custom) else {
            status = "Enter custom format instructions."
            return
        }
        pinInsertionTarget { ManagedTarget() }
        let speech = await withCheckedContinuation { continuation in SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) } }
        guard speech == .authorized, await AVCaptureDevice.requestAccess(for: .audio) else {
            target = nil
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
        guard audioFormat.sampleRate > 0, audioFormat.channelCount > 0 else { listening = false; status = "No usable microphone input."; return }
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
                else if let failure { self.finishSegment(restart: false); self.status = failure }
            }
        }
        do {
            engine.prepare()
            try engine.start()
            status = liveInsertion && target == nil ? "Listening… Copy fallback; target unavailable." : "Listening…"
        }
        catch { finishSegment(restart: false); status = error.localizedDescription }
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
        if !phrase.isEmpty { enqueue(phrase) }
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
                    let next = try await RevisionEngine.revise(previous, with: phrase, presentation: presentation)
                    guard !Task.isCancelled, self.generation == id else { return }
                    self.commitRevision(next)
                } catch {
                    guard !Task.isCancelled, self.generation == id else { return }
                    self.queue.requeueFront(phrase)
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
    func pinInsertionTarget(_ acquire: () -> ManagedTarget?) {
        target = liveInsertion ? acquire() : nil
    }

    func commitRevision(_ next: RevisionSnapshot) {
        _ = history.record(previous: revision, next: next)
        revision = next
        publishOutput(next.output)
    }

    private func publishOutput(_ text: String) {
        guard text != output else { return }
        output = text
        if liveInsertion, let target, !target.replace(with: text) {
            self.target = nil
            status = "Target changed or unsupported. Use Copy; live insertion stopped."
        }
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
        output = ""
        transcript = ""
        status = "Ready"
    }
}

@main
struct SpeakAsApp: App {
    @StateObject private var capture = Capture()
    var body: some Scene {
        MenuBarExtra("SpeakAs", systemImage: "waveform") {
            VStack(alignment: .leading, spacing: 10) {
                Text("SpeakAs").font(.title2.bold())
                Text("Speak freely. Capture in any form.").foregroundStyle(.secondary)
                Picker("Format", selection: $capture.format) { ForEach(CaptureFormat.allCases) { Text($0.rawValue).tag($0) } }.disabled(capture.listening || capture.processing)
                if capture.format == .custom { TextField("Format instructions", text: $capture.custom).disabled(capture.listening || capture.processing) }
                Toggle("Live insertion (experimental)", isOn: $capture.liveInsertion).disabled(capture.listening || capture.processing)
                Button("Request Accessibility permission") { AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) }
                Button(capture.listening ? "Stop listening" : "Start listening") { capture.toggle() }.disabled(capture.processing && !capture.listening)
                Text("Shortcut: Control–Option–Space (start from target app)").font(.caption)
                Text(capture.status).font(.caption).foregroundStyle(.secondary)
                if capture.processing { ProgressView().controlSize(.small) }
                Text(capture.transcript).foregroundStyle(.secondary).font(.caption)
                ScrollView { Text(capture.output.isEmpty ? "Your captured content appears here." : capture.output).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }.frame(minHeight: 130, maxHeight: 280)
                HStack { TextField("Or type a phrase to test", text: $capture.typed).onSubmit { capture.submitTyped() }; Button("Apply") { capture.submitTyped() }.disabled(capture.listening || capture.processing) }
                HStack { Button("Copy") { capture.copy() }; Button("Undo") { capture.undo() }.disabled(capture.listening || capture.processing); Button("Retry") { capture.retry() }; Button("Clear") { capture.clear() } }
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }.padding().frame(width: 390).onAppear { capture.installShortcut() }
        }.menuBarExtraStyle(.window)
    }
}
