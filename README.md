# SpeakAs

**Speak freely. Capture in any form.**

SpeakAs is a standalone macOS menu-bar app that turns natural speech into a living document. Instead of appending a raw transcript, it uses Apple’s on-device system language model to preserve useful material, replace superseded facts, merge duplicates, and reshape the complete result in the format you chose.

MVP1 supports bullet points, prose, outlines, action items, and custom format instructions. It also provides typed input for low-friction testing, local undo, clipboard copy, a global Control–Shift–Command–Space shortcut, and experimental insertion into the focused plain-text field.

**Use MVP2 for new documents** enables the experimental semantic revision engine and continuous on-device speech recognition. The choice takes effect after Clear or relaunch. MVP1 is the default while MVP2's replay and interactive acceptance checks are underway.

## Privacy and requirements

- Apple Silicon Mac running macOS 26 or later.
- Xcode 26 / Swift 6.2 or later.
- Apple Intelligence enabled and its on-device model ready.
- A locale supported by on-device Speech recognition.
- Microphone and Speech Recognition permission for voice capture.
- Accessibility permission for experimental insertion.

SpeakAs has no cloud transcription or generation service, analytics, API keys, or third-party model downloads. SpeechAnalyzer uses Apple's installed speech asset for the current locale. The menu offers an explicit **Install speech asset** action when Apple supports the locale and the asset is missing. The on-device fallback sets `requiresOnDeviceRecognition` after checking locale support. Language-model requests use `SystemLanguageModel.default` locally.

## Build and test

From the repository root in PowerShell (`pwsh`):

```powershell
swift build
swift test
bash ./scripts/build.sh
open dist/SpeakAs.app
```

The script produces `dist/SpeakAs.app`, ad-hoc signed for local development. It is not notarised or signed for distribution.

For repeated live-insertion testing, use an Apple Development signing identity from your Keychain:

```powershell
./scripts/rebuild-development.ps1
```

This command finds the sole Apple Development identity in your Keychain, builds and verifies `dist/development/SpeakAs.app`, quits any SpeakAs copy running from this repository after the build succeeds, and opens the replacement. It defaults to a debug build. Pass `-Configuration release` for a release build or `-NoLaunch` to leave the verified app closed.

If Keychain has multiple matching identities, pass the exact identity name or certificate hash shown by `security find-identity -v -p codesigning`:

```powershell
./scripts/rebuild-development.ps1 -SigningIdentity 'CERTIFICATE_HASH'
```

Grant the signed build access once in **System Settings → Privacy & Security → Device Control and Data Access** (labelled **Accessibility** on some macOS versions). Keep using the same bundle ID, signing identity and app path for subsequent tests.

To record recognised dictation while testing, save any open draft and rebuild with logging enabled.

```powershell
./scripts/rebuild-development.ps1 -LogDictation
Get-Content -LiteralPath (Join-Path $HOME 'Library/Logs/SpeakAs/Dictation.log') -Wait
```

The private local log appends timestamped JSON records. An `input` record gives each accepted source an ID and includes its transcript for closed legacy segments and final SpeechAnalyzer spans. A `state` record links each revision attempt to its source IDs and shows the outcome, the stored items, the rendered document and any pending input or error. Retry, Undo and Clear also record the resulting state. Raw typed submissions and audio are excluded. The document snapshots can include text produced from typed input. Rebuild without `-LogDictation` to stop logging. Earlier entries stay in the file until you remove it.

Run `bash ./scripts/smoke-test-model.sh` to check typed dictation with the on-device Apple Intelligence model. The suite runs 65 scenarios covering context, mixed requests, spoken corrections and long documents, including the live replays. To try a scenario in the app, paste each turn into the typed field as a single line. [Original scenarios](Tests/SpeakAsTests/TypedDictationScenarios.swift) · [Expanded scenarios](Tests/SpeakAsTests/ExpandedTypedDictationScenarios.swift)

When correcting an existing point, name the item and the new value together. For example, “Move the kiln inspection to Thursday.” A reference like “make that Thursday” can use recent context when it identifies one item. You can also confirm an existing rule and add a separate exception, as in “The visitor counter still shuts at five on weekdays, but on public holidays it shuts at noon.”

When you start a document with a longer English dictation, SpeakAs keeps whole sentences and attaches clearly signalled follow-up details to their bullets. Corrections to existing items use targeted replacements to preserve surrounding details. For example, changing a deadline from Tuesday at 3 pm to Wednesday afternoon can replace the old time as well as the day.

Follow the [audio fixture guide](Tests/Fixtures/spoken-revision.md) to replay a recording.

Run the deterministic MVP2 replay and capture scheduling tests with `swift test --filter 'SemanticRevisionTests|CaptureSchedulingTests'`. On a Mac with Apple Intelligence, run a paired typed replay with both engines. Use the same Mac, OS, locale and power conditions throughout the timing comparison.

```powershell
pwsh -NoProfile -Command {
    $env:SPEAKAS_TEST_MVP2 = '1'
    $env:SPEAKAS_REPLAY_RUNS = '5'
    swift test --filter SemanticRevisionTests
    exit $LASTEXITCODE
}
```

Run `swift test --filter LiveInsertionTests` for the insertion safety tests. They use in-memory targets and need no Accessibility permissions.

To run the full suite with both opt-in integrations, use a child PowerShell process so the flags apply only to that run:

```powershell
pwsh -NoProfile -Command {
    $env:SPEAKAS_TEST_AUDIO = '1'
    $env:SPEAKAS_TEST_MODEL = '1'
    swift test
    exit $LASTEXITCODE
}
```

## Use

1. Open SpeakAs; it appears in the menu bar.
2. Choose a format. For Custom, enter non-empty format instructions.
3. Optionally enable live insertion and grant Accessibility permission.
4. If using insertion, focus a disposable plain-text document at the intended selection or caret.
5. Press Control–Shift–Command–Space to start speaking, then press it again to stop. You can also use the menu buttons.
6. If insertion is off or stops safely, use Copy and paste the result yourself.

Typed input follows the same revision path without microphone capture. It is useful for checking semantic behaviour and format instructions.

For MVP2, wait for the queued revisions to finish after Stop or use Copy to take the latest committed document immediately. If a revision fails, use Retry or **Copy pending input** to recover the recognised speech or typed text. The menu also retains ambiguous input for later clarification.

## How revision works

With legacy recognition, a 1.5-second pause in changed partial transcription closes the current speech segment. Recognition immediately starts another segment while model requests are processed in FIFO order. SpeechAnalyzer uses one continuous audio stream. Volatile results update the preview. Final speech is queued in audio order, with short delays for completed thoughts, longer delays for continuations and a four-second limit once stable text is waiting. Stop drains accepted audio and flushes the remaining final text.

MVP2 passes fresh evidence and a bounded set of relevant document items to one guided semantic request. Named corrections can reach items from earlier in the conversation. SpeakAs validates the complete batch before committing and preserves untouched items. Undo restores the document and display together. Related items appear together in bullets and prose, with group names in the outline and action-item views.

Built-in formats render the stored items directly and show matching text once even if it has multiple item IDs. Action items shows a checklist and keeps supporting facts under Notes. For Custom, the local model formats the stored items in a separate request.

Live insertion pins the focused Accessibility element, its full text, and the selected range when listening starts. Before writing, SpeakAs reselects the managed range and verifies the selection, focus, and exact expected text. A focus change, external edit, unsupported setter, or failed verification permanently stops insertion for that session while leaving the generated content available to copy. Turning live insertion off drops the pinned target, including for Undo.

- See [Architecture](docs/ARCHITECTURE.md) for the current component and state-flow details.
- See the [MVP2 semantic processing proposal](docs/MVP2-SEMANTIC-PROCESSING.md) for the design and evaluation criteria.

## Verification status

Verified locally on 1 December 2026 with Apple Swift 6.4.2 and the macOS 27.2 SDK:

- Debug compilation with `swift build`.
- Unit tests cover revision, the shortcut, and live insertion, including duplicate items, exact corrections, grounded removals, UTF-16 ranges, lost focus, external edits, setter failures, local Undo, and clipboard fallback. The opt-in integration suites cover typed revisions, custom formatting and recorded speech with the local model.
- Release app assembly and ad-hoc code-signature verification.

The following checks require interactive use, permissions, audio hardware, and local Apple Intelligence assets. They remain experimental until completed on representative apps and locales:

- Microphone transcription, pause-boundary accuracy, and continued capture during model inference.
- Semantic output quality across all built-in and custom formats.
- Global shortcut behaviour across foreground applications and keyboard configurations.
- Real cross-application Accessibility insertion in a disposable TextEdit plain-text document and compatibility with other editors.

## Manual acceptance checks

1. In typed mode, apply `Launch Monday, use blue, support dark mode.` Then apply `Actually Wednesday, green instead, add offline support.` Verify Monday and blue disappear, Wednesday and green replace them, and both dark mode and offline support remain.
2. Repeat for prose, outline, action items, and a custom format. Clear between independent tests.
3. Use the [spoken revision fixture](Tests/Fixtures/spoken-revision.md) to test local speech and check output after each phrase. Then test stop/restart and speech during inference. Check for missed words at segment boundaries.
4. In a disposable TextEdit plain-text document, type `Before 😀 REPLACE ME after`. Enable insertion in SpeakAs, select just `REPLACE ME`, and start capture from TextEdit with the shortcut. Speak two phrases and check that the second revision updates the same span. The prefix, emoji and suffix should stay intact. Repeat with a caret instead of a selection.
   - During a fresh capture, switch to a different disposable document before the next revision. Check that SpeakAs leaves both documents unchanged and the result remains available via Copy. Return to the first document and confirm insertion stays off for the session.
   - During another fresh capture, edit the prefix yourself between revisions. Check that SpeakAs preserves the edit, stops writing, and keeps generating output for Copy.
5. Disable Apple Intelligence or deny permissions and confirm that useful errors appear without cloud fallback or lost output.
6. Test undo, retry, clear, and copy. Exercise a long document and confirm model-context errors remain recoverable.
7. Enable MVP2 and Clear. Check a named late correction after several unrelated points. During a recording, pause at a hesitation and continue the sentence, then speak the final words just before Stop. Check the preview, the final checkpoint and Copy while the queue drains. On a supported locale without an installed asset, verify legacy on-device capture, install the asset using the menu, then start a new recording.

## Troubleshooting live insertion

The menu keeps the insertion failure visible separately from the listening status. From PowerShell, run the insertion tests and save a report:

```powershell
./scripts/test-live-insertion.ps1
```

For a real cross-app check, launch the current build, enable Live insertion, then run:

```powershell
./scripts/test-live-insertion.ps1 -Live -DevelopmentBuild -Seconds 40
```

Omit `-DevelopmentBuild` when testing the ad-hoc bundle.

During the capture window, focus a disposable TextEdit document and use the SpeakAs shortcut to dictate a phrase. The runner prints the result for the last attempt in the window and saves the log in `dist/diagnostics/`. Exit codes are 0 for a verified replacement, 1 for a reported failure, and 2 if there is insufficient evidence. If macOS requires elevated access to its log stream, rerun with `-UseSudo`. Accessibility permission for SpeakAs itself is granted in System Settings.

SpeakAs logs failure codes and state changes locally. It excludes transcripts, generated text, target document contents, and clipboard contents.

## Known limitations

- Legacy recognition can lose or duplicate words when restarting at pauses. Its closed segments can contain the latest partial transcript.
- Model inference can take seconds, semantic output varies by model version, and long documents can exceed the local model context.
- The model can misinterpret a phrase or target the wrong item. A custom layout can omit details from the displayed text while the stored items remain available for later edits.
- Accessibility does not provide atomic compare-and-swap. An external edit can theoretically occur between verification and writing.
- Rich text, formatting preservation, secure fields, arbitrary web editors, app-specific adapters, and automatic clipboard pasting are unsupported.
- SpeakAs registers its global shortcut at launch. If registration fails, the menu shows a shortcut error and Start listening remains available.
- Sessions are memory-only. There is no persistence, installer, notarised release, or update mechanism.

## Apple API references

The implementation was reviewed against current Apple documentation on 1 December 2026:

- [SystemLanguageModel](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel)
- [LanguageModelSession](https://developer.apple.com/documentation/foundationmodels/languagemodelsession)
- [SFSpeechRecognitionRequest](https://developer.apple.com/documentation/speech/sfspeechrecognitionrequest)
- [SFSpeechAudioBufferRecognitionRequest](https://developer.apple.com/documentation/speech/sfspeechaudiobufferrecognitionrequest)
- [SFSpeechRecognizer](https://developer.apple.com/documentation/speech/sfspeechrecognizer)
- [NSEvent](https://developer.apple.com/documentation/appkit/nsevent)
- [Accessibility](https://developer.apple.com/documentation/applicationservices)

## Licence

SpeakAs is available under the [MIT Licence](LICENSE).
