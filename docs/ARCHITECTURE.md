# SpeakAs MVP1 architecture

## Goals and boundaries

SpeakAs is a local-first macOS menu-bar application. Its data plane is intentionally limited to Apple system frameworks:

```text
Microphone -> AVAudioEngine -> Speech (on device) -> phrase queue
                                                       |
Typed phrase ------------------------------------------+
                                                       v
current document -> Foundation Models (on device) -> replacement document
                                                       |
                                      +----------------+----------------+
                                      v                                 v
                              menu-bar output                    guarded AX insertion
                                      |
                              clipboard / undo
```

There is no server, persistence layer, telemetry, account, API key, or external model runtime.

## Components

### SwiftUI app shell

`SpeakAsApp` owns one `Capture` object for the app lifetime. `MenuBarExtra` exposes format selection, capture controls, status, generated output, typed input, copy, undo, retry, and clear.

### Capture coordinator

`Capture` is `@MainActor`-isolated because it publishes UI state and coordinates AppKit, AVFoundation, Speech, Foundation Models, and Accessibility objects. It owns three related state machines:

- Recognition: stopped, starting, listening, or ending a segment.
- Revision: idle or processing a serial FIFO queue.
- Insertion: disabled, pinned to a verified target, or failed closed.

UUIDs identify the current recognition segment and revision generation. Old callbacks compare their UUID before changing state. Clear replaces the generation UUID and cancels the worker, preventing an in-flight result from repopulating cleared output.

### Speech segmentation

An `SFSpeechAudioBufferRecognitionRequest` receives microphone buffers from one `AVAudioEngine` tap. The request requires on-device recognition and reports partial results. Each changed partial result resets a 1.5-second task. Timer expiry, a final result, or an explicit stop closes the request and removes the tap. A non-empty latest transcript becomes one revision phrase.

A new recognition segment can begin while the revision worker is processing earlier phrases. This keeps capture responsive without making document revisions concurrent.

### Revision engine

`RevisionQueue` preserves phrase order. The worker removes one phrase, creates a `LanguageModelSession`, and asks for a guided `Revision` value containing the complete replacement document. On success, it records the previous snapshot for undo and commits the new output. On failure, it returns the phrase to the front of the queue and waits for Retry or Clear.

Creating a fresh model session for each phrase prevents an implicit session transcript from duplicating the explicit complete-document snapshot. The prompt contract requires preservation of unaffected facts, removal of superseded facts, duplicate merging, and no invented assistant answer.

### Accessibility insertion

`ManagedTarget` captures the focused `AXUIElement`, its complete string value, and selection range. A replacement proceeds only when:

1. the same element remains focused;
2. its complete value matches the expected snapshot;
3. selected-range and selected-text attributes are writable;
4. both setters succeed; and
5. the resulting complete value matches the locally calculated UTF-16 replacement.

Any failure discards the target and leaves the menu-bar output available for clipboard copy. This is optimistic concurrency checking, not an atomic transaction; Accessibility offers no compare-and-swap operation.

## Test seams

`RevisionCore.swift` contains deterministic logic that does not require permissions or Apple Intelligence: format resolution, queue ordering and failed-item requeueing, undo rules, prompt construction, and UTF-16 replacement matching Accessibility ranges.

Framework integration remains a manual test because it depends on hardware, system assets, permission decisions, focus, and behaviour of the target application.

## Security and privacy posture

- Recognition refuses locales without on-device support and sets `requiresOnDeviceRecognition`.
- Generation uses `SystemLanguageModel.default` only after availability checks.
- Captured content and generated documents remain in process memory unless the user copies or inserts them.
- Insertion is opt-in and stops on uncertainty.
- Privacy-sensitive capabilities have purpose strings in `Info.plist`.
