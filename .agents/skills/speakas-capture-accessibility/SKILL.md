---
name: speakas-capture-accessibility
description: Change or review SpeakAs audio capture and live insertion. Use for Speech recognition, pause segmentation, permissions, shortcuts, focus tracking, and AX text replacement.
---

# Work on capture and Accessibility

Treat capture and external text mutation as failure-sensitive state machines.

- Require on-device recognition; never add cloud fallback.
- Install at most one audio tap and remove it on every stop, failure, or restart path.
- Guard callbacks with recognition identity or cancellation so old segments cannot mutate current state.
- Preserve the last non-empty partial transcript when a pause closes a segment.
- Register the global shortcut at launch, report registration failures in the menu, and suppress repeats until release.
- Pin the focused AX element and its complete value at session start.
- Before replacement, confirm focus and the complete value still match, and required attributes are settable.
- Update the expected snapshot and range only after the setter and full-value verification succeed.
- On mismatch or failure, stop insertion, retain output for Copy, and never silently retarget.

Do not weaken full-value verification to cursor-only checks: AX does not provide atomic compare-and-swap. Compile first, then manually test pause boundaries, stop/restart, speech during inference, shortcut and denial paths. Test insertion only in a disposable plain-text document; focus changes and external edits must stop future writes.
