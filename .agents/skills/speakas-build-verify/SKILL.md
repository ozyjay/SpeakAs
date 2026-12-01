---
name: speakas-build-verify
description: Build, package, and verify SpeakAs. Use for compile failures, tests, app-bundle or signing changes, launch checks, and release readiness.
---

# Build and verify SpeakAs

Inspect `Package.swift`, `scripts/build.sh`, `Info.plist`, and affected source first. Preserve the macOS 26 and on-device constraints unless explicitly changed.

Run checks proportionate to the work in PowerShell (`pwsh`):

1. `swift build` for compilation.
2. `swift test` for automated behaviour.
3. `bash ./scripts/build.sh` for the default ad-hoc build. Follow the README's `SPEAKAS_SIGN_IDENTITY` workflow when testing privacy permissions across rebuilds.
4. `codesign --verify --deep --strict` for signature verification. To check signing continuity, compare the designated requirement across different builds.

Both outputs are local testing builds. Use the README acceptance checks for manual validation. Exercise typed input before checks requiring Apple Intelligence, Speech, microphone, or Accessibility permissions. Report automated and manual results separately; record an environment block as unverified rather than as a product failure.
