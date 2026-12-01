# SpeakAs

**Speak freely. Capture in any form.**

An experimental native macOS menu bar app for voice-to-format capture. Speak naturally, and revise a living document rather than append a transcript. No external API keys or model downloads beyond Apple's system assets.

## Requirements

- Apple Silicon Mac running macOS 26 or later, Xcode 26 / Swift 6.2 or later.
- Apple Intelligence enabled, with its on-device model ready; supported local speech recognition locale.
- Microphone and Speech Recognition permission; Accessibility (and potentially Input Monitoring) for the experimental global shortcut and insertion.

## Build

```sh
./scripts/build.sh
open dist/SpeakAs.app
```

This is an ad-hoc signed development build, not a notarised distribution. The app is in the menu bar. Open it once to register the shortcut. Select a format, optionally enable live insertion, then focus a plain-text editor and press Control–Option–Space to start or stop. Without live insertion, use Copy and paste manually. Typed input lets you exercise the semantic revision engine without using the microphone.

## MVP design

Speech recognition uses `SFSpeechRecognizer` with on-device recognition required, not cloud fallback. A pause in changed partial transcription (1.5 seconds) ends a segment; recognition restarts while model requests are processed serially. Each request sends the current document and one new phrase to Apple's `SystemLanguageModel` and uses guided generation to return a complete replacement. This simpler snapshot strategy works across formats; stable-ID editing operations and richer incremental state are future work.

Formats: bullets, prose, outline, action items and custom instructions. Copy, local undo and clear are available. Capture sessions remain in memory; there is no app-level telemetry, storage or network service.

Live insertion is opt-in and experimental. It pins an accessibility text element at session start, replaces the original selection or inserts at the caret, and verifies the entire expected text before every subsequent edit. If focus changes, the text changes externally, or accessibility setters fail, automatic insertion stops and the output remains available for copying. Use only a disposable plain-text document until compatibility is tested. Accessibility APIs do not offer atomic compare-and-swap; external changes between verification and writing remain possible. Rich text, secure fields and arbitrary web editors are not supported targets.

## Manual acceptance checks

1. In typed mode, apply “Launch Monday, use blue, support dark mode.” Then “Actually Wednesday, green instead, add offline support.” Verify old date and colour disappear, dark mode remains, offline support appears.
2. Repeat for prose, outline, tasks and custom format. Clear between independent tests.
3. Test local speech, pause detection, stop, and speech during inference. Check for missed words at segment boundaries.
4. In a disposable TextEdit plain-text document, enable insertion, focus the caret, use the shortcut, and verify only the managed range changes. Switch focus or manually edit the document and ensure subsequent updates stop writing.
5. Disable Apple Intelligence or deny permissions and check that useful errors appear. Verify no cloud fallback.
6. Test undo, retry, clear and copy. Test long documents; model context limits may cause errors.

## Known limitations / status

Initial source prototype; not yet compiled against the macOS SDK or run on a Mac. Global shortcut, speech segmentation, generated output accuracy, and AX replacement require testing. Restarting speech recognition at pauses can lose boundary words. The final partial transcription is used rather than waiting for a final recogniser result. Model inference can take seconds. No automatic clipboard pasting, rich-text preservation, app-specific adapters, persistent sessions or installer yet. Opening the menu can change focus, so use the shortcut from the target application. No licence selected yet; public source does not itself grant reuse rights.

## Publish

After reviewing and choosing a licence, from this folder on a Mac with authenticated GitHub CLI:

```sh
git init -b main
git add .
git commit -m "Initial SpeakAs macOS MVP"
gh repo create ozyjay/SpeakAs --public --source=. --remote=origin --push
```

References: [Foundation Models](https://developer.apple.com/documentation/foundationmodels), [Speech](https://developer.apple.com/documentation/speech), [Accessibility](https://developer.apple.com/documentation/applicationservices).
