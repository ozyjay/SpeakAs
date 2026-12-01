---
name: speakas-revision-engine
description: Change or review SpeakAs document revision behaviour. Use for Foundation Models prompts, guided output, formats, serial queueing, retry, undo, clear, and stale results.
---

# Work on the revision engine

SpeakAs stores facts and tasks with stable IDs. Preserve these invariants:

- Apply a validated batch of targeted edits. Keep untouched items intact and require a separate, grounded operation for removal.
- Render from the stored items. Custom model output is presentation only.
- Process phrases serially so each sees the latest committed output.
- Reject cancelled or stale generation results after clear or session replacement.
- Retain the last successful output and enough queue state to retry failures.
- Record undo history when stored items or rendered output change. Restore both together.

Keep guided generation and the prompt contract aligned. Action items may include owners or deadlines only when stated.

From PowerShell (`pwsh`), run `bash ./scripts/smoke-test-model.sh` for typed corrections and explicit removal. See `Tests/Fixtures/spoken-revision.md` for replaying the recording and checking that dark mode keeps its original ID and text. Repeat model tests when checking consistency.
