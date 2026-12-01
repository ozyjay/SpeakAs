# SpeakAs contributor guidance

## Scope and product constraints

These instructions apply to the whole repository. SpeakAs is a native macOS menu-bar app that turns local speech or typed phrases into revisions of a living document.

The MVP objective is to keep capture effortless while producing useful structured content: accept phrases continuously, revise the latest complete document in the selected format, and make the result available even when speech, generation, or insertion fails. Prefer a safe clipboard fallback over risky automation.

- Support Apple Silicon on macOS 26 or later with Swift 6.2 or later.
- Keep Speech transcription and Foundation Models processing on device. Do not add cloud fallback, telemetry, API keys, third-party model downloads, or network services unless explicitly requested.
- Treat Accessibility insertion as experimental and fail closed. Never overwrite a target after focus or its complete expected text has changed.
- Preserve useful output on microphone, model, permission, or Accessibility failure and give an actionable recovery message.
- Do not broaden support claims beyond tested plain-text targets. Rich text, secure fields, and arbitrary web editors are unsupported.

## Repository map

- `Sources/SpeakAs/`: app code.
- `Tests/SpeakAsTests/`: automated tests.
- `Package.swift`: targets and deployment settings.
- `Info.plist`: bundle and privacy metadata.
- `scripts/build.sh`: app assembly and signing, with opt-in Apple Development signing for repeated live-insertion checks.
- `README.md`: user workflow, verification status, and limitations.
- `docs/ARCHITECTURE.md`: component boundaries and state flows.

Keep small changes local. Extract cohesive types when adding unrelated state would make a file difficult to reason about.

## Shell preference

Prefer PowerShell (`pwsh`) for terminal commands, documentation examples, and shell snippets in responses. Label fenced shell examples `powershell`. Use PowerShell syntax for environment variables and call existing Bash scripts explicitly with `bash` from PowerShell.

## Build and validation

Run the narrowest useful checks first:

```powershell
swift build
swift test
bash ./scripts/build.sh
```

- Use typed input for revision checks before requiring microphone access.
- Speech, shortcuts, permissions, Foundation Models, and Accessibility changes need the relevant manual checks in `README.md` on a compatible Mac.
- Use only a disposable plain-text document for insertion checks.
- Never claim hardware-, permission-, or Apple Intelligence-dependent behaviour was verified when it was not.

## Implementation expectations

- Keep UI-observed mutable state and AppKit/Accessibility interactions on `@MainActor`.
- Preserve cancellation and stale-result guards: cleared or replaced sessions must reject old recognition and generation callbacks.
- Keep model requests serial. Apply validated edits to the latest stored items and preserve the IDs and text of untouched items.
- Add or update privacy usage descriptions when introducing a protected capability.
- Update the README and architecture document when commands, requirements, behaviour, or limitations change.

## Project skills

- `speakas-build-verify`: compilation, tests, app packaging, signing, and release verification.
- `speakas-revision-engine`: formats, Foundation Models prompting, queueing, undo, retry, and stale results.
- `speakas-capture-accessibility`: speech, segmentation, permissions, shortcut handling, and safe Accessibility insertion.
