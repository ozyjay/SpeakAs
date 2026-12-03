# SpeakAs MVP2 implementation proposal — Agentic semantic processing

**Status** — Proposed, 3 December 2026. The baseline describes checkout `cdf7ad8`. Published results are attributed below. The design, expected trade-offs and acceptance criteria are proposals awaiting SpeakAs validation.

## Product intent

People should be able to keep their attention on a primary activity while SpeakAs organises the thoughts they speak aloud. A person can introduce a point, change topic, and later elaborate on, correct or retract the original point in ordinary language. SpeakAs should group related thoughts across that sequence and revise the living artefact without requiring the speaker to locate entries, dictate formatting or confirm routine changes.

Fidelity comes before polish. Preserve the speaker’s facts, qualifications, uncertainty, names, quantities and intent, including details that do not fit a tidy summary. Grouping should preserve distinct observations and their exceptions. Keep interaction quiet: a passive indication of pending work, a brief recovery message when needed, and the existing controls for stop, copy, undo and retry.

## Repository baseline

- Live microphone capture uses one `AVAudioEngine` tap and an on-device `SFSpeechRecognizer` request with partial results. A 1.5-second pause in changed partial text, a final result or a stop closes the segment. The latest non-empty transcript becomes a phrase. The opt-in recorded-speech integration test already uses `SpeechAnalyzer` with `SpeechTranscriber`. [Live capture](../Sources/SpeakAs/SpeakAs.swift) · [Recorded-speech integration](../Tests/SpeakAsTests/SpokenRevisionIntegrationTests.swift)
- Speech and typed phrases feed a serial queue. The engine uses fresh on-device Foundation Models sessions and guided output to propose changes against the current document, with a short excerpt and affected IDs from the last committed edit available for relevant references. Swift validates additions, exact replacements and grounded removals, and preserves untouched fact and task IDs and text. Some follow-ups receive a separate model review. Built-in rendering is deterministic and custom model formatting is presentation only. [Revision engine](../Sources/SpeakAs/RevisionEngine.swift) · [Evidence checks](../Sources/SpeakAs/RevisionEvidence.swift) · [Document](../Sources/SpeakAs/RevisionDocument.swift)
- Snapshots are memory-only. The worker commits document and rendered output together, keeps undo history, retains failed phrases for retry and rejects stale callbacks after Clear. Experimental Accessibility insertion verifies the pinned element, full value and selected range before writing, verifies the result and stops insertion on failure. Output remains available for Copy. [Revision core](../Sources/SpeakAs/RevisionCore.swift) · [MVP1 architecture](ARCHITECTURE.md)

## Proposed processing loop

```text
Speech or typed input → normalised events → adaptive trigger → serial revision worker
                                             recent stable spans + relevant item snapshots
                                                           ↓
                                             local inference → typed proposal
                                                           ↓
                                         Swift validation → commit → render and publish
```

### Capture and scheduling

1. Introduce a common input event carrying a capture generation, ordered source ID or audio time range, text and stability. Where the device, locale and Apple speech assets support it, use a continuous `SpeechAnalyzer` session with `SpeechTranscriber`. Treat volatile results as replaceable by time range and let them update a passive preview or inform timing. Use only finalised speech or explicit typed submission as edit evidence. On stop, drain finalised results before the last revision. Keep the current on-device recogniser as a capability fallback and mark its closed-segment text separately in replay, since that text can be a last partial. If neither speech path is available, keep typed capture and show the recovery step. [Apple’s SpeechAnalyzer walkthrough](https://developer.apple.com/videos/play/wwdc2025/277/)
2. Schedule from stable text using cheap signals such as sentence boundaries, pauses, an unfinished clause, and cues that a correction or qualification is arriving. Debounce over hesitations, submit sooner when a thought appears complete, and force a flush at a configurable age or size limit and on stop. Start with rules and compare against the fixed pause baseline. Use one serial worker and coalesce adjacent pending spans within the budget. When input outpaces inference, keep excess stable spans queued in order. If a local queue limit is reached, make the backlog visible and stop accepting input safely with the retained text available.
3. Include a bounded, overlapping tail of recent stable spans to supply context across boundaries. Tag each span as new evidence, deferred evidence or previously processed context. Track the consumed batch and source IDs in Swift so overlap and retry cannot create duplicate work. A deferred span stays pending, with bounded reconsideration linked to new evidence or stop. Context eviction leaves earlier artefact items addressable by ID.

### Inference and artefact state

- Define a model-independent request and response in Swift. Pass the new evidence, bounded recent context, relevant item snapshots, allowed actions and request budgets. Return a typed plan or a defer/no-change outcome, plus a typed failure when inference is unavailable. Use an Apple Foundation Models adapter first, with a fresh or explicitly bounded `LanguageModelSession` and guided `@Generable` output. A fixture adapter should return recorded or scripted plans through the same interface. Set separate caps for instructions and schema, new input, overlap, item excerpts, tool replies and reserved output, all within the model’s context limit. [Apple’s Foundation Models guide](https://developer.apple.com/documentation/FoundationModels/generating-content-and-performing-tasks-with-foundation-models)
- Swift owns the persistent, addressable artefact state across events and model sessions. Build on existing IDs and snapshots with item versions, evidence references and lightweight topic associations. Use deterministic ranking over the current artefact to supply a small candidate set, including recent IDs and named older items. Start with session memory. If restart recovery is adopted, persist the minimum versioned artefact snapshot locally through an atomic write. Keep raw audio and transcript history out of that snapshot.
- The initial plan supports add, revise, group, retract and defer/no change. Swift assigns new IDs. Updates reference an existing ID and expected version or exact span, with source evidence from the new or deferred input. Prefer grouping by association so related items keep their identities. Require explicit grounding before retracting an item or merging duplicate content. When a target remains ambiguous, preserve the competing items and keep the evidence available for a later natural clarification.
- Use the same semantic state and actions across output formats. Bullets, prose, outlines and task views project the artefact in different ways. For example, “The north door sticks”, followed several topics later by “The north door only sticks after rain”, should qualify the original observation in place and preserve the intervening topics in every format.
- Start with one inference request per processing event and preselected context. If replay shows a gap on older or ambiguous references, trial a tightly bounded read-only tool that searches or fetches excerpts from the current artefact snapshot. Limit calls, returned items and bytes or tokens, and apply a deadline. Treat retrieved text as data and expose only the pinned local snapshot to the tool. Compare this variant with the one-request, tool-free path. [Apple’s tool-calling guide](https://developer.apple.com/documentation/foundationmodels/expanding-generation-with-tool-calling)

### Commit, recovery and privacy

Validate the complete plan against the current session generation, base revision, item IDs and versions, source spans, unique replacement matches, duplicate or conflicting targets, and operation limits. Apply it to a copy, preserving untouched IDs and text. Commit the new state, built-in rendering, consumption records and undo checkpoint together. Keep custom formatting derived from the validated state. Reject invalid or stale plans before publishing. Guided generation checks structure, while evidence and replay checks address semantic correctness.

On cancellation, validation failure, model unavailability or context overflow, keep the last successful output and retain unresolved input for retry or copying. A bounded retry may trim optional context while retaining the evidence and required target snapshot. Avoid retry loops for ambiguous references. Undo restores state and rendering together, and marks the undone batch as consumed so overlap cannot reapply it automatically. Clear invalidates in-flight work and drops pending inputs and any saved session state. Gate the experimental path so it can be disabled in favour of MVP1 while the last valid artefact remains copyable. Send only committed output through the existing guarded Accessibility path and keep Copy available if the pinned target changes.

An optional reconciliation pass after stop can examine bounded groups of unresolved evidence and related items for missed corrections, omissions or duplicates. Run it through the same typed plan and validation, with a separate undo checkpoint. Keep the latest committed output available immediately. Enable reconciliation only if replay demonstrates a net gain in fidelity at an acceptable stop-time cost.

Keep capture, inference and retrieval on device, with no cloud fallback, telemetry or third-party model downloads. Use synthetic or consented fixtures for replay, with explicit opt-in for any real transcript or audio recording. Keep content out of normal diagnostics. If restart recovery or local replay capture ships, define local file permissions, retention and deletion controls before enabling it, including how Clear removes app-managed session data. Exports through Copy and insertion remain explicit user actions or use the existing opt-in insertion control.

## Strategies to compare

| Strategy | Mechanism | Expected trade-off to test |
| --- | --- | --- |
| Full regeneration | Generate the entire artefact from the accumulated transcript or the previous artefact plus new input. | Can reconsider global structure. Prompt or output cost grows with the session, and unrelated details may drift or disappear. Use as an experimental comparator. |
| Rolling-window replacement | Regenerate a recent transcript or output span from overlapping source chunks and replace the mapped span. | Bounds the active rewrite and can fix nearby self-corrections. Corrections that address material outside the window require another mechanism. |
| Typed actions over addressable state | Generate a bounded plan from fresh speech, recent overlap and relevant items. Swift applies grounded operations to stable IDs. | Supports edits to older items without rewriting unrelated material. Target selection, schema and validation add complexity. Select this as the first prototype because it extends MVP1’s revision model. |

Direct replacement returns new text for an entire artefact or mapped span. Typed state updates name the affected items and operations. A uniquely matched replacement inside one item can still be a typed operation, preserving its other details.

## Published evidence and implications

- Jiang et al.’s 2026 **AgenticASR** preprint describes a refiner that concatenates overlapping ASR chunks and replaces the matching clean-text span. Its three-chunk variant performed close to its offline variant on the paper’s rephrase and explanation measures. That motivates overlap for nearby self-repairs. Corrections targeting earlier semantic items in SpeakAs require a separate evaluation. [AgenticASR preprint](https://arxiv.org/abs/2607.28175) · [Online inference ablation](https://arxiv.org/html/2607.28175v1#S4)
- Li et al. (ACL 2023) introduced TERTiUS for interactive dictation with natural-language editing commands and evaluated edited-text prediction and small editing programs. They reported an accuracy–latency trade-off across model sizes. Use the two output representations as comparators and measure both quality and latency on SpeakAs inputs. [Toward Interactive Dictation](https://aclanthology.org/2023.acl-long.854/)
- Huang et al. (Interspeech 2022) reported lower word error rate and median end-of-segment latency on their long-form YouTube audio task when their streaming ASR segmenter used acoustic and decoded-text features. This motivates testing completion cues alongside pauses. Their result concerns boundaries inside an ASR model. SpeakAs would schedule semantic revisions above the recogniser. [E2E Segmenter, ISCA proceedings](https://www.isca-archive.org/interspeech_2022/huang22_interspeech.html) · [DOI](https://doi.org/10.21437/interspeech.2022-38)

## Phased MVP and acceptance criteria

| Phase | Scope | Acceptance criteria |
| --- | --- | --- |
| 1. Replay and typed prototype | Measure MVP1, add the inference boundary, and prototype the single-pass typed plan with current capture and session state. | Checkpoint fixtures cover additions, elaboration, grouping, retractions, immediate corrections and a named late correction after its source span has left the window. The named target keeps its ID, unrelated items keep their IDs and text, and an ambiguous correction leaves candidate items intact. Scripted plans replay deterministically. |
| 2. Live capture and adaptive scheduling | Add the capability-gated SpeechAnalyzer adapter, overlap, bounded queue handling and adaptive triggering. | Volatile replacements cause zero document writes. Finalised spans are processed once despite overlap or retry. Stop drains stable input through the final checkpoint. Speech arriving during inference remains ordered. Clear and restarts reject stale callbacks. Verify supported and fallback paths on a compatible Mac. |
| 3. Evaluate optional capabilities | Compare deterministic lookup with selective retrieval, trial final reconciliation, and evaluate local restart recovery if needed. | Enable retrieval only if repeatable late-correction gains justify added latency, token and energy cost. Enable reconciliation only if it improves final output without altering unrelated items or delaying Copy. If persistence is adopted, test recovery of a valid snapshot after interruption and deletion on Clear. |

Across phases, require zero commits of invalid or stale batches, zero unintended mutations in deterministic safety fixtures, and zero new writes after a failed Accessibility guard. Test permission denial, model errors, context limits, queue pressure, retry and undo with a copyable last successful output. Manual live insertion checks use a disposable plain-text document. Agree numerical performance budgets after measuring MVP1 on the reference Mac and before evaluating the candidate in the same conditions.

## Replay and measurements

Seed replay with existing typed scenarios and the recorded-speech fixture, then add timed events for hesitations, volatile replacements, interleaved topics, repeated statements, late corrections and ambiguous references. Specify intended atomic facts, qualifiers, grouping and expected corrections at intermediate and final checkpoints. Replay ideal transcripts to isolate semantic behaviour, then replay recorded recognition events to expose capture and scheduling errors. Re-run live audio separately for end-to-end timing and energy. Use scripted plans to reproduce validator behaviour and repeated local model runs to measure variability. Compare MVP1 and the three strategies on equivalent inputs and scoring, using the same model where feasible. Record hardware, OS and model version, locale, settings and run count. Record cap overruns and failed cases in the comparison. [Typed scenarios](../Tests/SpeakAsTests/TypedDictationScenarios.swift) · [Recorded-speech fixture](../Tests/Fixtures/spoken-revision.md)

| Metric | Measurement |
| --- | --- |
| Intent fidelity and grouping | Score the share of expected atomic facts and qualifiers expressed correctly, unsupported or contradicted claims, and false joins or splits between topics. Record checkpoints and final state. |
| Corrections and retractions | Measure correct target and value, removal of superseded content, and collateral changes. Report immediate and late cases separately. A late correction targets material whose source span has left the active window. |
| Omissions and duplicates | Count expected details absent and repeated semantic units beyond the first. Score stored state and rendered output separately. |
| Churn | Count unintended changes to previously accepted items, including deleted or reissued IDs, changed text and unnecessary moves between groups. |
| Latency and interaction | Report median and p95 time from the end of the relevant speech to visible commit, with finalisation, queueing and inference components. Track stop to final output, backlog and the interventions needed per session. |
| Energy | Compare energy per minute of capture and per committed revision on the same Mac with matched speech, output format and power conditions. Identify the instrument and label proxy measurements where direct energy is unavailable. |
| Token budget | Record per-event and per-session token use for input, schema, output and tool replies where observable, with labelled estimates elsewhere. Report p95, maximum, budget overruns and calls per committed revision. |
