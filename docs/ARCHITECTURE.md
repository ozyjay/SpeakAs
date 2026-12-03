# SpeakAs MVP1 architecture

## Goals and boundaries

SpeakAs is a local-first macOS menu-bar application. Its data plane is intentionally limited to Apple system frameworks:

```text
Microphone -> AVAudioEngine -> Speech (on device) -> phrase queue
                                                       |
Typed phrase ------------------------------------------+
                                                       v
stored items -------> Foundation Models (on device) -> proposed edits
                                                       v
                                      validate -> apply -> render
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

`SpeakAsDelegate` owns one `Capture` object for the app lifetime. It registers the system-wide hot key at launch and unregisters it on quit. `MenuBarExtra` observes the capture state and exposes format selection, capture controls, status, generated output, typed input, copy, undo, retry, and clear.

### Capture coordinator

`Capture` is `@MainActor`-isolated because it publishes UI state and coordinates AppKit, AVFoundation, Speech, Foundation Models, and Accessibility objects. It owns three related state machines:

- Recognition: stopped, starting, listening, or ending a segment.
- Revision: idle or processing a serial FIFO queue.
- Insertion: disabled, pinned to a verified target, or failed closed.

UUIDs identify the current recognition segment and revision generation. Old callbacks compare their UUID before changing state. Clear replaces the generation UUID and cancels the worker, preventing an in-flight result from repopulating cleared output.

### Speech segmentation

An `SFSpeechAudioBufferRecognitionRequest` receives microphone buffers from one `AVAudioEngine` tap. The request requires on-device recognition and reports partial results. Each changed partial result resets a 1.5-second task. Timer expiry, a final result, or an explicit stop closes the request and removes the tap. A non-empty latest transcript becomes one revision phrase.

A new recognition segment can begin while the revision worker is processing earlier phrases. This keeps capture responsive without making document revisions concurrent.

When the signed development bundle enables dictation logging, capture appends the recognised text as each non-empty speech segment closes. It writes to a private local file before queuing the segment for revision, so a revision retry adds no duplicate transcript entry.

### Revision engine

`RevisionQueue` preserves phrase order. `RevisionEngine` starts a fresh on-device `LanguageModelSession` per phrase. The document stores independent facts and tasks with IDs assigned by the app.

For follow-ups such as “make that” or “change the last item”, the model receives a short excerpt of the last committed document-changing phrase and the IDs it added or updated, alongside the current document. The model uses this context to resolve references. The snapshot keeps the excerpt in memory so undo restores the previous context and clear drops it. A removal-only edit clears the reference context.

A standalone backward reference can target a single recent item. When multiple recent items are possible targets, that reference leaves them intact. When a phrase follows the reference with an explicit addition, the engine plans both commands in order against a draft and commits the combined result as one revision.

For a new document, shorter dictation uses guided extraction. For three or more sentences in English, `DictationSegments` keeps the original sentence wording, attaches clearly signalled continuations and uses the model to identify action items. For a follow-up, the model proposes exact replacements within existing items, separate removals and genuinely new points. `RevisionEvidence` checks the proposals against the current phrase. A replacement must match a unique span in its target. A removal must quote the current phrase and identify a unique target. The engine applies the validated batch to a copy of the document.

Short English extracts can also join a requirement to the point it qualifies. A quantity-only correction can keep the original specification intact. When a correction names a weekday and a part of the day, the engine can replace a stale clock time along with the weekday. Additions that merely repeat an applied quantity, handover or deadline correction are dropped. A temporal follow-up can name the subject from the preceding clause when a single stored item corroborates it.

An explicit English substitution such as “use green instead of blue” can replace a single value in place when the old value identifies one item and one span. For other corrections, the same source clause must identify the stored item and supply the new words, or use a reference resolved to that item. A short weekday correction such as “actually Wednesday” can change the only item with a weekday. Assignment and confirmation clauses supply no evidence for a correction. A separate holiday schedule can be added alongside confirmed weekday hours.

Standalone purchase requests can add an item even if the model proposed overwriting an earlier purchase. A shared verb such as “pick up” provides insufficient evidence to overwrite a pickup. Recognised status questions, hypotheticals and negated edit instructions are omitted from revision input. Explicit edit requests phrased as questions and positive requests alongside a negated edit still go through revision.

Standalone observations such as “I see the charter” are appended as notes using the spoken wording. A bare observation opener such as “I see” and a one-word fragment already covered by an existing item leave the document intact. In a mixed turn, observational clauses are treated as supporting additions.

For risky or incomplete follow-up proposals, a separate on-device model session reviews the source dictation, the stored items and the validated draft edits. It can flag a substantial rewrite and propose missing corrections or additions. Reviewed additions need a quote from the current dictation. Swift validates repairs against the same document and commits one batch. The reviewer is used for rejected corrections, substantial rewrites, a named reference that overrides recent context, and action requests with an empty draft. A reference that still matches multiple items leaves them intact and prompts the user to name the item.

`RevisionDocument` applies the batch to a copy and rejects unknown IDs, duplicate targets, and empty item text. Unaddressed items retain their ID, kind, and text. Built-in layouts render matching text once across item IDs and prefer checklist entries over identical notes in grouped layouts. Custom layouts use a second local model request whose output is only used for presentation.

The worker commits the new items and rendered text together and records the previous snapshot for Undo. On failure, it leaves the snapshot intact, returns the phrase to the front of the queue, and offers Retry or Clear.

### Accessibility insertion

`SystemInsertionTarget` wraps the focused `AXUIElement` and rejects secure text fields reported by macOS. `ManagedTarget` pins the adapter, its complete string value, and selection range. A replacement proceeds only when:

1. the same element remains focused;
2. its complete UTF-16 value matches the expected snapshot and the range has valid text boundaries;
3. selected-range and selected-text attributes are writable;
4. setting the selection succeeds, and selection, focus, and value still match on readback;
5. the text setter succeeds and the resulting value matches the locally calculated replacement.

Any failure discards the target and leaves the menu-bar output available for clipboard copy. Both revisions and Undo use the same publication path. Turning off live insertion clears the pin. Verification and the final write are separate Accessibility calls, so another app can still change the document between them.

## Test seams

`RevisionCore.swift` and `RevisionDocument.swift` contain deterministic logic for format selection, edits, queue ordering, undo, and UTF-16 replacement matching Accessibility ranges.

Opt-in integration tests exercise the production revision engine with typed input and a recording transcribed by SpeechAnalyzer. The insertion unit tests use in-memory targets to exercise the production safety checks and how Capture handles success and failure. Live capture and cross-application Accessibility compatibility still require interactive checks.

## Security and privacy posture

- Recognition refuses locales without on-device support and sets `requiresOnDeviceRecognition`.
- Generation uses `SystemLanguageModel.default` only after availability checks.
- Captured content and generated documents remain in process memory unless the user copies or inserts them. Unified logs record local state changes and numeric Accessibility errors without storing the content.
- Insertion is opt-in and stops on uncertainty.
- Privacy-sensitive capabilities have purpose strings in `Info.plist`.
