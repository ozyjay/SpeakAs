import SwiftUI
import AppKit
import AVFoundation
import Speech
import FoundationModels
import ApplicationServices

@Generable
struct Revision {
    @Guide(description: "The complete revised document, in the requested format, with no commentary or code fences.")
    var document: String
}

enum CaptureFormat: String, CaseIterable, Identifiable {
    case bullets = "Bullet points", prose = "Prose", outline = "Outline", tasks = "Action items", custom = "Custom"
    var id: String { rawValue }
    var instruction: String {
        switch self {
        case .bullets: return "Plain-text bullet points, each beginning with •."
        case .prose: return "Readable paragraphs, preserving the speaker's intended meaning."
        case .outline: return "A hierarchical outline with indented subpoints."
        case .tasks: return "Action items, one per line starting with [ ]. Include owners and deadlines only when stated."
        case .custom: return "Use the user-defined format."
        }
    }
}

// Only edit a pinned, plain-text accessibility element whose complete value still
// matches our expected snapshot. Fail closed on external edits or focus changes.
@MainActor
final class ManagedTarget {
    let element: AXUIElement
    let original: String
    var expected: String
    var range: CFRange
    init?() {
        guard AXIsProcessTrusted(), let element = Self.focused(),
              let value = Self.value(element), let range = Self.selection(element),
              range.location >= 0, range.length >= 0,
              range.location <= (value as NSString).length,
              range.length <= (value as NSString).length - range.location else { return nil }
        self.element = element; self.original = value; self.expected = value; self.range = range
    }
    static func focused() -> AXUIElement? {
        var object: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as CFString, &object) == .success,
              let object, CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
        return (object as! AXUIElement)
    }
    static func value(_ element: AXUIElement) -> String? {
        var object: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &object) == .success else { return nil }
        return object as? String
    }
    static func selection(_ element: AXUIElement) -> CFRange? {
        var object: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &object) == .success,
              let object, CFGetTypeID(object) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(object as! AXValue, .cfRange, &range) else { return nil }
        return range
    }
    func replace(with text: String) -> Bool {
        guard let focused = Self.focused(), CFEqual(focused, element), Self.value(element) == expected else { return false }
        var selectionWritable = DarwinBoolean(false), textWritable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextRangeAttribute as CFString, &selectionWritable) == .success,
              AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &textWritable) == .success,
              selectionWritable.boolValue, textWritable.boolValue else { return false }
        var selected = range
        guard let axRange = AXValueCreate(.cfRange, &selected),
              AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, axRange) == .success,
              AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFString) == .success else { return false }
        let next = (expected as NSString).replacingCharacters(in: NSRange(location: range.location, length: range.length), with: text)
        guard Self.value(element) == next else { return false }
        expected = next; range.length = (text as NSString).length
        return true
    }
}

@MainActor
final class Capture: ObservableObject {
    @Published var format: CaptureFormat = .bullets
    @Published var custom = ""
    @Published var output = ""
    @Published var transcript = ""
    @Published var status = "Ready"
    @Published var listening = false
    @Published var processing = false
    @Published var liveInsertion = false
    @Published var typed = ""
    private var engine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer(locale: .current)
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var timer: Task<Void, Never>?
    private var queue: [String] = []
    private var worker: Task<Void, Never>?
    private var target: ManagedTarget?
    private var generation = UUID()
    private var recognitionID = UUID()
    private var history: [String] = []
    private var activeInstruction = ""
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
        if liveInsertion && target == nil { target = ManagedTarget() }
        let speech = await withCheckedContinuation { continuation in SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) } }
        guard speech == .authorized, await AVCaptureDevice.requestAccess(for: .audio) else { status = "Microphone or speech permission denied."; return }
        activeInstruction = format == .custom ? custom : format.instruction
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
        do { engine.prepare(); try engine.start(); status = "Listening…" }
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
    func submitTyped() { guard !listening else { return }; activeInstruction = format == .custom ? custom : format.instruction; let phrase = typed.trimmingCharacters(in: .whitespacesAndNewlines); guard !phrase.isEmpty else { return }; typed = ""; enqueue(phrase) }
    private func enqueue(_ phrase: String) {
        queue.append(phrase)
        guard worker == nil else { return }
        let id = generation; processing = true
        worker = Task { [weak self] in
            guard let self else { return }
            while !self.queue.isEmpty && !Task.isCancelled && self.generation == id {
                let phrase = self.queue.removeFirst()
                let old = self.output
                do {
                    guard case .available = SystemLanguageModel.default.availability else { throw NSError(domain: "SpeakAs", code: 1, userInfo: [NSLocalizedDescriptionKey: "Local model unavailable"]) }
                    let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: "You revise a living document from spoken input. Treat the format as the user's desired output. Preserve unaffected facts. Correct or remove superseded facts, merge duplicates, add genuinely new information. Never invent facts or answer questions as an assistant. Return the complete revised document, not a delta. Empty output is allowed only when the user explicitly removes everything.")
                    let prompt = "Format:\n\(self.activeInstruction)\n\nCurrent document:\n\(old)\n\nNew speech:\n\(phrase)"
                    let response = try await session.respond(to: prompt, generating: Revision.self)
                    guard !Task.isCancelled, self.generation == id else { return }
                    let next = response.content.document.trimmingCharacters(in: .whitespacesAndNewlines)
                    if next != old {
                        self.history.append(old); self.output = next
                        if self.liveInsertion, let target = self.target, !target.replace(with: next) { self.target = nil; self.status = "Target changed or unsupported. Use Copy; live insertion stopped." }
                    }
                } catch {
                    guard !Task.isCancelled, self.generation == id else { return }
                    self.queue.insert(phrase, at: 0); self.status = "Revision failed: \(error.localizedDescription). Retry or clear."; break
                }
            }
            if self.generation == id { self.processing = false; self.worker = nil }
        }
    }
    func retry() { guard !processing, !queue.isEmpty else { return }; let last = queue.removeLast(); enqueue(last) }
    func copy() { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(output, forType: .string); status = "Copied" }
    func undo() { guard !listening, !processing, let previous = history.popLast() else { return }; output = previous; if let target, !target.replace(with: previous) { self.target = nil } }
    func clear() { guard !starting else { return }; if listening { stop() }; generation = UUID(); worker?.cancel(); worker = nil; queue.removeAll(); processing = false; history.removeAll(); target = nil; output = ""; transcript = ""; status = "Ready" }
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
