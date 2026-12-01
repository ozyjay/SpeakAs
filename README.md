# SpeakAs

**Speak freely. Capture in any form.**

SpeakAs is a standalone macOS menu-bar app that turns natural speech into a living document. Instead of appending a raw transcript, it uses Apple’s on-device system language model to preserve useful material, replace superseded facts, merge duplicates, and reshape the complete result in the format you chose.

MVP1 supports bullet points, prose, outlines, action items, and custom format instructions. It also provides typed input for low-friction testing, local undo, clipboard copy, a global Control–Option–Space shortcut, and experimental insertion into the focused plain-text field.

## Privacy and requirements

- Apple Silicon Mac running macOS 26 or later.
- Xcode 26 / Swift 6.2 or later.
- Apple Intelligence enabled and its on-device model ready.
- A locale supported by on-device Speech recognition.
- Microphone and Speech Recognition permission for voice capture.
- Accessibility permission for the global shortcut and experimental insertion.

SpeakAs has no cloud service, analytics, API keys, or external model downloads. Speech requests set `requiresOnDeviceRecognition`, after confirming the locale reports `supportsOnDeviceRecognition`. Language-model requests use `SystemLanguageModel.default` locally.

## Build and test

```sh
swift build
swift test
./scripts/build.sh
open dist/SpeakAs.app
```

The script produces `dist/SpeakAs.app`, ad-hoc signed for local development. It is not notarised or signed for distribution.

## Use

1. Open SpeakAs; it appears in the menu bar.
2. Choose a format. For Custom, enter non-empty format instructions.
3. Optionally enable live insertion and grant Accessibility permission.
4. If using insertion, focus a disposable plain-text document at the intended selection or caret.
5. Press Control–Option–Space to start speaking, then press it again to stop. You can also use the menu buttons.
6. If insertion is off or stops safely, use Copy and paste the result yourself.

Typed input follows the same revision path without microphone capture. It is useful for checking semantic behaviour and format instructions.

## How revision works

A 1.5-second pause in changed partial transcription closes the current speech segment. Recognition immediately starts another segment while model requests are processed in FIFO order. Each request contains the selected format, the current complete document, and one new phrase. Guided generation returns a complete replacement document.

Live insertion pins the focused Accessibility element, its full text, and the selected range when listening starts. Before every subsequent write, SpeakAs verifies focus and the complete expected text. A focus change, external edit, unsupported setter, or failed verification permanently stops insertion for that session while leaving the generated content available to copy.

See [Architecture](docs/ARCHITECTURE.md) for component and state-flow details.

## Verification status

Verified locally on 1 December 2026 with Apple Swift 6.4.2 and the macOS 27.2 SDK:

- Debug compilation with `swift build`.
- Six automated tests covering format resolution, custom-format validation, FIFO failure retry, undo history, UTF-16 Accessibility ranges, and prompt section construction.
- Release app assembly and ad-hoc code-signature verification.

The following checks require interactive use, permissions, audio hardware, and local Apple Intelligence assets. They remain experimental until completed on representative apps and locales:

- Microphone transcription, pause-boundary accuracy, and continued capture during model inference.
- Semantic output quality across all built-in and custom formats.
- Global shortcut behaviour across foreground applications and keyboard configurations.
- Accessibility insertion compatibility beyond a disposable TextEdit plain-text document.

## Manual acceptance checks

1. In typed mode, apply `Launch Monday, use blue, support dark mode.` Then apply `Actually Wednesday, green instead, add offline support.` Verify Monday and blue disappear, Wednesday and green replace them, and both dark mode and offline support remain.
2. Repeat for prose, outline, action items, and a custom format. Clear between independent tests.
3. Test local speech, pause detection, stop/restart, and speech during inference. Check for missed words at segment boundaries.
4. In a disposable TextEdit plain-text document, enable insertion, focus the caret, and use the shortcut. Verify only the managed range changes. Change focus and edit the document manually; each must stop subsequent writes.
5. Disable Apple Intelligence or deny permissions and confirm that useful errors appear without cloud fallback or lost output.
6. Test undo, retry, clear, and copy. Exercise a long document and confirm model-context errors remain recoverable.

## Known limitations

- Restarting recognition at pauses can lose or duplicate words near segment boundaries; the latest partial transcript is used instead of waiting indefinitely for a final result.
- Model inference can take seconds, semantic output varies by model version, and long documents can exceed the local model context.
- Accessibility does not provide atomic compare-and-swap. An external edit can theoretically occur between verification and writing.
- Rich text, formatting preservation, secure fields, arbitrary web editors, app-specific adapters, and automatic clipboard pasting are unsupported.
- The shortcut uses event monitors rather than a system-wide hot-key registration API, so conflicts are not detected.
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
