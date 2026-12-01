---
name: speakas-build-verify
description: Build, package, and verify SpeakAs. Use for compile failures, tests, app-bundle or signing changes, launch checks, and release readiness.
---

# Build and verify SpeakAs

Inspect `Package.swift`, `scripts/build.sh`, `Info.plist`, and affected source first. Preserve the macOS 26 and on-device constraints unless explicitly changed.

Run checks proportionate to the work:

1. `swift build` for compilation.
2. `swift test` for automated behaviour.
3. `./scripts/build.sh` for bundle assembly, metadata, resources, and ad-hoc signing.
4. `codesign --verify --deep --strict dist/SpeakAs.app` when signing is relevant.

The script produces an ad-hoc signed development app, not a notarised distribution. Use the README acceptance checks for manual validation. Exercise typed input before checks requiring Apple Intelligence, Speech, microphone, or Accessibility permissions. Report automated and manual results separately; record an environment block as unverified rather than as a product failure.
